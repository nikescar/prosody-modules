# Misc Systemd files

Here are some example files for use with systemd, currently mostly related to socket activation, which can be enabled in Prosody.

For a `prosody.service` file, see the one in used in our Debian releases at https://hg.prosody.im/debian/

The `.socket` files are grouped by service. Keep in mind that it is possible to customise which ports Prosody listens on and that these may need the
corresponding adjustment. For this reason, they are not included in our packages.

Socket activation can allow e.g. components to start and begin connecting to Prosody before Prosody is ready to accept those connections, improving
startup time.

Another thing is delaying start of Prosody until clients are connecting, which may seem less relevant given 24/7 connected clients but could be useful
in some scenarios.

```shell
install -m644 misc/systemd/prosody-*.socket /etc/systemd/system/
systemctl stop prosody
# enable the sockets you want, depending on modules and services enabled
systemctl enable --now prosody-c2s.socket prosody-s2s.socket prosody-component.socket prosody-http.socket
```

`prosody-c2s.socket`
:   Client-to-Server connections.

- `prosody-s2s.socket`
:   Client-to-Server connections.

- `prosody-component.socket`
:   Component-to-Server connections.

- `prosody-http.socket`
:   HTTP and HTTPS connections.
