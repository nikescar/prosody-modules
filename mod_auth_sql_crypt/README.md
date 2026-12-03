This is a fork of [mod_auth_sql] meant to help test the [Prosody implementation](https://hg.prosody.im/trunk/rev/294e35bc9821) of
[draft-bouchez-scram-mcf](https://datatracker.ietf.org/doc/draft-bouchez-scram-mcf/)

- Meant to provide a vehicle for testing the new [`crypt` SASL profile][doc:sasl_profiles#crypt]
- Supports the [`plain_test` SASL profile][doc:sasl_profiles#plain_test] when LuaPosix is installed.
