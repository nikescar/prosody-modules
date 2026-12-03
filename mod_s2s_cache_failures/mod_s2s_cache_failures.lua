--% requires: cachemanager

module:set_global();

local st = require "prosody.util.stanza";
local time = require "prosody.util.time";

local core_route_stanza = prosody.core_route_stanza;

local measure_failed_domains = module:metric(
	"gauge", "failed_domains", "",
	"Number of cached domain failures"
);

local measure_rejected_stanzas = module:metric(
	"counter", "failed_stanzas", "",
	"Number of rejected stanzas to failed domains"
);

-- domain -> { first = timestamp, last = timestamp, attempts = n, holdoff_until = timestamp, reason = string }
local domains = module:new_cache("domains", 1024);

-- This function returns an appropriate delay until we should retry connecting
-- It includes randomness, so that every Prosody server does not attempt
-- to reconnect to the target server at the same time (which may overload it
-- and cause further downtime). The logic and numbers here results in approximately
-- 15 retries per hour, with up to 30min between attempts.
local function get_holdoff_time(first_disconnect, last_disconnect)
	-- Retry for a server that has been down for 2 hours will be the same
	-- range as a server that has been down for 1 hour
	local downtime = math.min(3600, last_disconnect - first_disconnect);
	-- Range from at least 10-20s up to a range proportional to the downtime
	return math.random(math.floor(10 + downtime/4), math.floor(20 + downtime/2));
end

local function reason_text(reason)
	if type(reason) == "table" then
		return reason.text or reason.condition or tostring(reason);
	end
	return tostring(reason);
end

module:hook("s2sout-established", function (event)
	-- Successfully connected, so stop tracking this domain
	domains:set(event.session.to_host, nil);
end);

-- Note: 's2sout-destroyed' only fires for authenticated sessions, so failed
-- connection attempts (which never leave the 's2sout_unauthed' state) must be
-- caught via the generic 's2s-destroyed' event
module:hook("s2s-destroyed", function (event)
	local session, reason = event.session, event.reason;
	if session.direction ~= "outgoing" or session.type ~= "s2sout_unauthed" or not reason then
		return;
	end
	local domain = session.to_host;
	local current_time = time.now();
	local state = domains:get(domain) or { first = current_time, attempts = 0 };
	local holdoff_time = get_holdoff_time(state.first, current_time);
	state.last = current_time;
	state.attempts = state.attempts + 1;
	state.holdoff_until = current_time + holdoff_time;
	state.reason = reason_text(reason);
	domains:set(domain, state);
	module:log("info", "Preventing further connections to %s for %d seconds (%s)", domain, holdoff_time, state.reason);
end);

-- Priority -5 places this between mod_s2s's handlers for routing to an
-- existing session (-1) and opening a new one (-10): stanzas still go to
-- an in-progress connection attempt, but no new attempts are made during
-- the holdoff period.
local function route_remote(event)
	local stanza, domain = event.stanza, event.to_host;
	local domain_info = domains:get(domain);
	if not domain_info or time.now() >= domain_info.holdoff_until then
		-- Not failed, or holdoff expired: allow a new connection attempt
		return;
	end
	measure_rejected_stanzas:with_labels():add(1);
	if stanza.attr.type == "error" or (stanza.name == "iq" and stanza.attr.type == "result") then
		return true; -- Drop silently, these must not be replied to
	end
	local reply = st.error_reply(
		stanza,
		"wait",
		"remote-server-timeout",
		"Unreachable domain ("..domain_info.reason..")"
	);
	core_route_stanza(prosody.hosts[event.from_host], reply);
	return true;
end

function module.add_host(module)
	module:hook("route/remote", route_remote, -5);
end

module:hook("stats-update", function ()
	measure_failed_domains:with_labels():set(domains:count());
end);

module:add_item("shell-command", {
	section = "s2s";
	section_desc = "View and manage server-to-server connections";
	name = "reset_failures";
	desc = "Clear cache of connection failures";
	args = {
		{ name = "remote_host", type = "string" };
	};
	handler = function (_, remote_host)
		if remote_host then
			if domains:get(remote_host) == nil then
				return false, "No failure cached for "..remote_host;
			end
			domains:set(remote_host, nil);
			return true, "Reset failure cache for "..remote_host;
		end

		-- No remote host specified, so clear all
		domains:clear();
		return true, "Failure cache cleared";
	end;
});

module:add_item("shell-command", {
	section = "s2s";
	section_desc = "View and manage server-to-server connections";
	name = "show_failures";
	desc = "Show cache of connection failures";
	args = {
		{ name = "remote_host", type = "string" };
	};
	handler = function (shell, remote_host)
		local function show_domain_failures(domain, domain_info)
			domain_info = domain_info or domains:get(domain);
			if not domain_info then
				return false;
			end

			shell.session.print(domain..":");
			shell.session.print("  First disconnected:     "..os.date("%c", math.floor(domain_info.first)));
			shell.session.print("  Last disconnected:      "..os.date("%c", math.floor(domain_info.last)));
			shell.session.print("            because:      "..domain_info.reason);
			shell.session.print("  Reconnection attempts:  "..domain_info.attempts);
			shell.session.print("  No more attempts until: "..os.date("%c", math.floor(domain_info.holdoff_until)));

			return true;
		end
		if remote_host then
			if not show_domain_failures(remote_host) then
				return false, "No failure cached for "..remote_host;
			end
			return true, "Showing failure record for "..remote_host;
		end

		local c = 0;
		for domain, domain_info in domains:items() do
			c = c + 1;
			show_domain_failures(domain, domain_info);
		end

		return true, ("Showing %d failure records"):format(c);
	end;
});
