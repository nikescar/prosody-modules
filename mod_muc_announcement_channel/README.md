---
summary: Make a room with only every member beeing a visitor with no voice.
labels:
- Stage-Alpha
...

## Introduction

This module can strip voice from everyone below administrators automatically. Creating an "Announcement Channel". 
This works for privat rooms too.
Once enabled only Owners and Admins have voice. PMs are disabled too. Room is forced to be "moderated"

## Usage

### Room configuration

The module adds the following boolean field to the MUC configuration form to enable the feature:

**Convert room to announcement channel**


## Installation

For Module installation see below.
Then enable it under a muc like:

```lua
Component "conference.example.org" "muc"
modules_enabled = {
    "muc_announcement_channel";
}
```
