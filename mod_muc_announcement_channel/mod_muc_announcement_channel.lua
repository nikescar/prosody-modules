local st = require "prosody.util.stanza"

local FORM_FIELD = "{xmpp:prosody.im}muc#roomconfig_announcemen_channel"

-- set role for all already joined users
local function set_occupants_role(room, role)
	for _, occupant in room:each_occupant() do
		local affiliation = room:get_affiliation(occupant.bare_jid)

		if affiliation ~= "owner"
		and affiliation ~= "admin" then
			room:set_role(true, occupant.nick, role)
		end
	end
end

local function get_announcement(room)
	return room._data[FORM_FIELD]
end

local function set_announcement(room, announcement)
	announcement = announcement and true or nil
	if get_announcement(room) == announcement then return false end
	room._data[FORM_FIELD] = announcement
	return true
end

module:hook("muc-config-form", function(event)
	local room = event.room

	table.insert(event.form, {
		name = FORM_FIELD;
		type = "boolean";
		label = "Convert room to announcement channel";
		desc = "Removes voice from everyone not an admin, sets room moderated and removes PMs";
		value = room._data[FORM_FIELD] == true;
	})
end, 80-4) --after moderation form)


module:hook("muc-config-submitted", function(event)
	local room = event.room
	local submitted = event.fields[FORM_FIELD]

	if submitted ~= nil and set_announcement(room, submitted) then
		-- Changed
		event.status_codes["104"] = true

		if submitted then
			set_occupants_role(room, "visitor")
			room:set_allow_pm("none")
			-- Override allowpm field
			event.fields["muc#roomconfig_allowpm"] = "none"
		else
			set_occupants_role(room, "participant")
		end
	end

	if get_announcement(room) then
		-- Announcement room, always override the provided moderated option
		event.fields["muc#roomconfig_moderatedroom"] = true
		if room:set_moderated(true) then
			-- Changed
			event.status_codes["104"] = true
		end
	end
end, 25)

-- Reject voice requests while the feature is enabled.
module:hook("muc-voice-request", function(event)
	local room = event.room

	if not get_announcement(room) then
		return -- Ignore, not an announcement room
	end

	module:log("debug", "Blocked voice request from %s in %s",
		event.occupant.bare_jid, room.jid)

	-- Reply to the original request and stop further voice-request handling.
	event.origin.send(st.error_reply(
		event.stanza,
		"cancel",
		"not-allowed",
		"Voice requests are disabled in this room",
		room.jid
	))

	return true
end, 25)


-- Override the default role for rooms where voice restrictions are enabled.
module:hook("muc-get-default-role", function(event)
	local room = event.room

	if not get_announcement(room) then
		return nil -- default behaviour
	end

	if event.affiliation == "owner"
	or event.affiliation == "admin" then
		return nil -- default behaviour
	end

	return "visitor"
end, 75) --must execute before basically all similar modificators like mod_muc_auto_role.lua
