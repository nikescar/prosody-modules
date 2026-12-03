local usermanager = require "prosody.core.usermanager";

local set = require "prosody.util.set";
local st = require "prosody.util.stanza";

local host = module.host;

local function append_host(username)
	return username.."@"..host;
end

local function get_admins()
	local admins = set.new(usermanager.get_users_with_role("prosody:admin", host));
	admins:add_list(usermanager.get_users_with_role("prosody:operator", host))
	return admins / append_host;
end

function notify(text) --luacheck: ignore 131/notify
	local base_msg = st.message({ from = host })
		:text_tag("body", text);
	for admin_jid in get_admins() do
		local msg = st.clone(base_msg);
		msg.attr.to = admin_jid;
		module:send(msg);
	end
end
