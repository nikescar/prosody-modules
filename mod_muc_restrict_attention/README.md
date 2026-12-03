---
summary: Strip XEP-0224 Attention from affiliations in rooms
labels:
- Stage-Beta
...

# Introduction

This module can strip [XEP-0224 Attention] for certain affiliations in rooms.
By default it will only allow *Attention* from admins or above.
This can prevent unwanted noise, made with big public channels in mind.

# Configuring

## Enabling

``` {.lua}
Component "rooms.example.net" "muc"
modules_enabled = {
    "muc_restrict_attention";
}
```

## Settings

A default setting for all rooms can be provided in the config file, ("admins", "members", "participants", "none"), defaults to *"members"*.

``` {.lua}
muc_restrict_attention_by_default = "members"
```

The module adds a room configuration option to choose the setting per room, overwriting the default.

# Compatibility

Work with Prosody >= 13.0
