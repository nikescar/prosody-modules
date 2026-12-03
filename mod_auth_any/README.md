---
labels:
- 'Stage-Merged'
- 'Type-Auth'
summary: Authentication module that accepts any username and password
...

Introduction
============

This module accepts any username and password, which can be useful for
testing.

Configuration
=============

    authentication = "any"


SASL profiles
=============

This module provides the [`plain_test` profile](https://prosody.im/doc/sasl_profiles#plain_test).


Compatibility
=============

Should work with 0.8 and above.
