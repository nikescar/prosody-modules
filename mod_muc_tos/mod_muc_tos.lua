local mod_muc = module:depends("muc");

local time = require "util.time";
local st = require "util.stanza";
local jid = require "util.jid";
local uuid = require "util.uuid";
local cache = require "util.cache";
local tos_store = module:open_store("muc_tos_store", "keyval+");

local TOS_MESSAGE_FIELD = "{xmpp:prosody.im}muc#roomconfig_tos_message";
local TOS_MESSAGE_2_LANG_FIELD = "{xmpp:prosody.im}muc#roomconfig_tos_message_2_lang";
local TOS_MESSAGE_2_FIELD = "{xmpp:prosody.im}muc#roomconfig_tos_message_2";
local TOS_RECIPIENTS_FIELD = "{xmpp:prosody.im}muc#roomconfig_tos_recipients"
local delaysec = 2;

local max_users = module:get_option_integer("muc_tos_max_users", 400, 1, 10000);
local module_nick = module:get_option_string("muc_tos_module_nickname", "mod_muc_tos");
local loglevel = module:get_option_enum("muc_tos_loglevel", "debug", "info", "warn", "error")
local clear_data = module:get_option_boolean("muc_tos_clear_all_data", false);


-- Return the configured TOS message(s) for a room.
local function get_tos_message(room)
	return room._data.muc_tos_message or "";
end
local function get_tos_message_2_lang(room)
	return room._data.muc_tos_message_2_lang or "";
end
local function get_tos_message_2(room)
	return room._data.muc_tos_message_2 or "";
end


-- Return the configured TOS recipients, defaults to unaffiliated.
local function get_tos_recipients(room)
	return room._data.muc_tos_recipients or "unaffiliated";
end


-- Who should receive the TOS message.
local function should_send_tos(room, bare_jid)
	local recipients = get_tos_recipients(room);
	local affiliation = room:get_affiliation(bare_jid);

	if recipients == "none" then
		return false;
	elseif recipients == "everyone" then
		return true;
	elseif recipients == "admins" then
		return affiliation == "admin"
			or affiliation == "member"
			or affiliation == nil;
	elseif recipients == "members" then
		return affiliation == "member"
			or affiliation == nil;
	else -- unaffiliated
		return affiliation == nil;
	end
end


-- delete on cache evict
local function on_evict(room)
	return function(bare_jid)
		local start_time = time.monotonic();
		local ok, err = tos_store:set_keys(room.jid, {
			[bare_jid] = tos_store.remove;
		});

		if ok then
			local elapsed = time.monotonic() - start_time;
			module:log(loglevel,"Removed evicted TOS entry in room %q in %.3f seconds",room.jid, elapsed);
		else
			module:log("error","Failed to remove evicted TOS entry for user %q in room %q: %q",bare_jid, room.jid, err);
		end
	end;
end


local function load_room_cache(room)
	-- Return the existing in-memory cache if it has already been loaded.
	if room.tos_cache then return room.tos_cache; end

	-- Else create a fresh in-memory cache.
	room.tos_cache = cache.new(max_users, on_evict(room));
	module:log(loglevel, "Created TOS user cache for room %q with max size %q", room.jid, max_users);

	-- Load the complete persistent cache for this room.
	local start_time = time.monotonic();
	local stored_cache, err = tos_store:get(room.jid);
	if err then
		module:log("error", "Failed to load TOS user storage for room %q: %q", room.jid, err);
		return room.tos_cache;
	end

	if type(stored_cache) ~= "table" then
		module:log(loglevel, "No persistent TOS user storage found for room %q; starting empty", room.jid);
		return room.tos_cache;
	end

	-- Convert the stored entries into an array to sort
	local entries = {};

	for bare_jid, timestamp in pairs(stored_cache) do
			table.insert(entries, {
				jid = bare_jid;
				timestamp = timestamp;
			});
	end

	-- Sort oldest -> newest.
	table.sort(entries, function(a, b)
		return a.timestamp < b.timestamp;
	end);

	-- Prune the oldest entries if the stored user count exceeds max_users.
	-- Delete in a single operation, internal storage is extreamly slow otherwise
	local start_time2 = time.monotonic();
	local prune_count = #entries - max_users;
	if prune_count > 0 then
		local keys_to_remove = {};

		-- what to remove
		for i = 1, prune_count do
			keys_to_remove[entries[i].jid] = tos_store.remove;
		end

		local ok, err = tos_store:set_keys(room.jid, keys_to_remove);
		if not ok then
			module:log("error", "Failed to prune %d oldest TOS entries for room %q: %q", prune_count, room.jid, err);
		end

		-- Keep only the newest max_users entries.
		local remaining_entries = {};
		for i = prune_count + 1, #entries do
			table.insert(remaining_entries, entries[i]);
		end
		entries = remaining_entries;
		local elapsed = time.monotonic() - start_time2;
		module:log(loglevel, "Pruned %d oldest TOS entries for room %q in %.3f seconds; keeping %d users",prune_count, room.jid, elapsed, #entries);
	end

	-- Add entries to cache
	for _, entry in ipairs(entries) do
		room.tos_cache:set(entry.jid, entry.timestamp);
	end
	local elapsed = time.monotonic() - start_time;
	module:log(
		loglevel,
		"Finished loading TOS store for room %q in %.3f seconds: %d stored users, %d users in memory",
		room.jid,
		elapsed,
		#entries,
		room.tos_cache:count()
	);

	return room.tos_cache;
end


local function reset_tos_cache(room)
	room.tos_cache = cache.new(max_users, on_evict(room));
	local ok, err = tos_store:set(room.jid, nil);
	if ok then
		module:log(loglevel,"Cleared TOS user store for room %q after configuration change",room.jid);
		else
			module:log("error", "Failed to clear persistent TOS cache for room %q: %q", room.jid, err);
		end
end


local function handle_config_form(event)
	local room = event.room;

	table.insert(event.form, {
		type = "fixed";
		value = "Terms of Service";
	});

	table.insert(event.form, {
		name = TOS_MESSAGE_FIELD;
		type = "text-multi";
		label = "TOS message";
		desc = "Send a TOS message to unaffiliated users when they first join.";
		value = get_tos_message(room);
	});

	table.insert(event.form, {
		name = TOS_MESSAGE_2_LANG_FIELD;
		type = "text-single";
		label = "Language code for second language (e.g. 'en', 'de', 'fr' etc.)";
		desc = "Must be set and must not be 'en' for the second TOS body. Primary body must always be set.";
		value = get_tos_message_2_lang(room);
	});

	table.insert(event.form, {
		name = TOS_MESSAGE_2_FIELD;
		type = "text-multi";
		label = "Optional second language";
		desc = "Enter optional translated TOS message in another language.";
		value = get_tos_message_2(room);
	});

	table.insert(event.form, {
		name = TOS_RECIPIENTS_FIELD;
		type = "list-single";
		label = "Send TOS message to";
		desc = "Choose which room affiliations (and lower) receive the TOS message when joining.";
		value = get_tos_recipients(room);
		options = {
			{ label = "Nobody (Disabled)", value = "none" };
			{ label = "Unaffiliated", value = "unaffiliated" };
			{ label = "Members", value = "members" };
			{ label = "Admins", value = "admins" };
			{ label = "Everyone", value = "everyone" };
		};
	});
end

local function handle_config_submit(event)
	local room = event.room;
	local fields = event.fields;

	local old_message = get_tos_message(room);
	local old_message_2_lang = get_tos_message_2_lang(room);
	local old_message_2 = get_tos_message_2(room);
	local old_tos_recipients = get_tos_recipients(room);

	local new_message = fields[TOS_MESSAGE_FIELD] or "";
	local new_message_2_lang = fields[TOS_MESSAGE_2_LANG_FIELD] or "";
	local new_message_2 = fields[TOS_MESSAGE_2_FIELD] or "";
	local new_tos_recipients = fields[TOS_RECIPIENTS_FIELD] or old_tos_recipients;

	--the second field must not be english too
	if new_message_2_lang:lower() == "en" then
		module:log(loglevel == "debug" and "info" or loglevel, "Rejected English as second TOS language for room %q", room.jid);
		if event.actor then
			local fake_room_occupant = { bare_jid = room.jid };
			local uid = uuid.generate();

			module:send(st.message({
				["xml:lang"] = "en";
				type = "chat";
				from = room.jid .. "/" .. module_nick;
				to = event.actor;
				id = uid;
				})
				:tag("body"):text("The second TOS language cannot be English too. Rejected."):up()
				:tag("x", { xmlns = "http://jabber.org/protocol/muc#user" }):up()
				:tag("occupant-id", { xmlns = "urn:xmpp:occupant-id:0"; id = room:get_occupant_id(fake_room_occupant) }):up()
			);
		end
		return;
	end

	local changed = false;
	local reset = false;

	if new_message ~= old_message then
		room._data.muc_tos_message = new_message;
		changed = true;
		reset = true;
		module:log(loglevel,"TOS message %q for room %q",new_message == "" and "disabled" or "enabled/updated",room.jid);
	end

	if new_message_2_lang ~= old_message_2_lang then
		room._data.muc_tos_message_2_lang = new_message_2_lang;
		changed = true;
		reset = true;
		module:log(
			loglevel,
			"Second TOS language %q for room %q",
			new_message_2_lang == "" and "disabled" or ("set to " .. new_message_2_lang),
			room.jid
		);
	end

	if new_message_2 ~= old_message_2 then
		room._data.muc_tos_message_2 = new_message_2;
		changed = true;
		reset = true;
		module:log(loglevel, "Second TOS message %q for room %q", new_message_2 == "" and "disabled" or "enabled/updated", room.jid);
	end

	if new_tos_recipients ~= old_tos_recipients then
		room._data.muc_tos_recipients = new_tos_recipients;
		changed = true;
		module:log(loglevel, "TOS recipients changed to %q for room %q", new_tos_recipients, room.jid);
	end

	if changed then
		event.status_codes["104"] = true
		if reset then reset_tos_cache(room); end
	end

end

-- main function
local function handle_new_occupant(event)
	local room = event.room;
	local message = get_tos_message(room);
	local message_2_lang = get_tos_message_2_lang(room);
	local message_2 = get_tos_message_2(room);

	if message == "" then
		return;
	end
	local occupant = event.occupant;
	local bare_jid = occupant.bare_jid;
	-- Check whether this user should receive the TOS message.
	if not should_send_tos(room, bare_jid) then return; end

	module:log(loglevel, "Planning TOS message for user %q in room %q in %d seconds.", bare_jid, room.jid, delaysec);

	-- Give the client a better chance to receive the message.
	-- The server cannot reliably know when the client is actually ready.
	module:add_timer(delaysec, function()

		--load / create / assign cache(s)
		local tos_cache = load_room_cache(room);

		-- If this JID is already in the cache, the user has already
		-- received the TOS message.
		if tos_cache:get(bare_jid) then
			module:log(loglevel, "Found user %q in TOS cache of room %q, not sending message", bare_jid, room.jid);
			return;
		end

		-- Use the room JID as the stable identity for this server-generated message.
		local fake_room_occupant = { bare_jid = room.jid };
		local uid = uuid.generate();

		local stanza = st.message({
			["xml:lang"] = "en";
			type = "chat";
			from = room.jid .. "/" .. module_nick;
			to = occupant.jid;
			id = uid;
		})
		:tag("x", { xmlns = "http://jabber.org/protocol/muc#user" }):up()
		:tag("occupant-id", { xmlns = "urn:xmpp:occupant-id:0"; id = room:get_occupant_id(fake_room_occupant) }):up()
		:tag("body"):text(message):up()

		if message_2_lang ~= "" and message_2 ~= "" then
			stanza:tag("body", { ["xml:lang"] = message_2_lang }):text(message_2):up()
		end

		module:send(stanza)

		-- Store in-memory cache.
		local timestamp = time.now();
		tos_cache:set(bare_jid, timestamp);
		module:log(loglevel, "User %q in room %q got TOS message. Cache contains %d/%d users", bare_jid,room.jid, tos_cache:count(), max_users);

		-- Store on disk
		local ok, err = tos_store:set_key(room.jid, bare_jid, timestamp);

		if ok then
			module:log(loglevel, "Saved user to persistent TOS store");
		else
			module:log("error","Failed to persist TOS cache entry for user %q in room %q: %q",bare_jid,room.jid,err);
		end

	end);
end


local function deny_module_nick(event)
	local occupant = event.dest_occupant or event.occupant;

	if jid.resource(occupant.nick) ~= module_nick then
		return;
	end
	module:log(loglevel, "Denied reserved nickname in room %q", event.room.jid);
	event.origin.send(st.error_reply(
		event.stanza,
		"cancel",
		"conflict",
		nil,
		event.room.jid
	));
	return true;
end


-- remove all caches on reload, e.g. for new cache sizes
function module.unload()
	local count = 0;
		local all_rooms = mod_muc.each_room()
	for room in all_rooms do
		if room.tos_cache then
			room.tos_cache = nil;
			count = count + 1;
		end
	end

	module:log(loglevel == "debug" and "info" or loglevel, "Cleared %d in-memory TOS caches", count);
end


-- run to delete all data if clear_data is set
function module.ready()
	if not clear_data then return; end

	module:log("warn",
		"Clearing all persistent TOS data for host %s",
		module.host
	);

	local async = require "prosody.util.async";
	local n_processed, n_deleted, n_errors = 0, 0, 0;

	local async_delete_data = async.runner(function()
		for room_jid in tos_store:items() do
			n_processed = n_processed + 1;
			-- Delete the complete storage entry for this room.
			local ok, err = tos_store:set(room_jid, nil);

			if ok then
				n_deleted = n_deleted + 1;
			else
				n_errors = n_errors + 1;
				module:log("error",
					"Failed to delete TOS data for room %s: %s",
					room_jid, tostring(err)
				);
			end

			if n_processed % 50 == 0 then
				module:log("loglevel", "Processed %d rooms...", n_processed);
				async.sleep(0);
			end
		end

		-- Invalidate caches attached to currently loaded rooms.
		for room in mod_muc.each_room() do
			room.tos_cache = nil;
		end

		if n_errors > 0 then
			module:log("error","TOS cleanup finished: %d deleted, %d errors (%d processed)",n_deleted, n_errors, n_processed);
		else
			module:log(loglevel == "debug" and "info" or loglevel,"TOS cleanup finished: %d room entries deleted",n_deleted);
		end
	end);

	async_delete_data:run(true);
end


-- only "run the module" if it is not used to delete all data
if not clear_data then
	--to disallow the nickname the module sends from:
	module:hook("muc-occupant-pre-join", deny_module_nick);
	module:hook("muc-occupant-pre-change", deny_module_nick);

	--room config:
	module:hook("muc-config-form", handle_config_form, 70.1); --insert directly before "Other options"
	module:hook("muc-config-submitted", handle_config_submit);

	--main function:
	module:hook("muc-occupant-session-new", handle_new_occupant);
end
