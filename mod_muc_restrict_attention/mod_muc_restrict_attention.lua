local loglevel = module:get_option_enum("muc_restrict_attention_loglevel", "debug", "info", "warn", "error")

local restrict_by_default = module:get_option_enum("muc_restrict_attention_by_default",
	"members",
	"admins",
	"participants",
	"none",
	"false",
	false
)

if restrict_by_default == false
or restrict_by_default == "false" then
	restrict_by_default = "none"
end

local restriction_field = "{xmpp:prosody.im}muc#roomconfig_restrict_attention"

local function get_restrict(room)
	return room._data.restrict_attention or restrict_by_default
end

module:hook("muc-config-form", function(event)
	local room, form = event.room, event.form

	local restriction_options = {
		{ label = "Admins", value = "admins" },
		{ label = "Members", value = "members" },
		{ label = "Participants", value = "participants" },
		{ label = "Nobody", value = "none" },
	}

	table.insert(form, {
		name = restriction_field,
		type = "list-single",
		label = 'Strip "XEP-0224 - Attention" from:',
		value = get_restrict(room),
		options = restriction_options,
		desc = "Do not allow using attention for the selected affiliation and lower"
	})
end, 80-7)


module:hook("muc-config-submitted", function(event)
	local room, fields = event.room, event.fields
	local new_restrict = fields[restriction_field]

	if new_restrict == nil then return; end

	if new_restrict ~= get_restrict(room) then
		if new_restrict == restrict_by_default then
			room._data.restrict_attention = nil
		else
			room._data.restrict_attention = new_restrict
		end
		event.status_codes["104"] = true
	end

end)


local function filter_attention_tag(tag)
	if tag.attr.xmlns == "urn:xmpp:attention:0" then
		return nil
	end
	return tag
end


module:hook("muc-occupant-groupchat", function(event)
	local stanza, room = event.stanza, event.room

	if stanza.attr.type ~= "groupchat" then return; end

	local restrict = get_restrict(room)
	if restrict	== "none" then return; end

	local from_affiliation = room:get_affiliation(stanza.attr.from)
	if from_affiliation == "owner" then return; end

	local do_restrict = false

	if restrict == "admins" then
		do_restrict = true
	elseif restrict == "members" then
		do_restrict = from_affiliation == "member" or not from_affiliation
	elseif restrict == "participants" then
		do_restrict = not from_affiliation
	end

	if do_restrict then
		stanza:maptags(filter_attention_tag)
	end
end, 15)
