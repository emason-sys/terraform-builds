# Developer access guide: mobile application servers

This guide is for developers working on the mobile application backend. You'll have SSH access to two Linux servers
(Ubuntu 24.04). You don't need, and won't get, an Oracle Cloud account.

| Server | How you reach it | What runs there |
|---|---|---|
| **App server** (`mobileapp-app`) | SSH directly to `<APP_SSH_IP>` | The application (API) behind the load balancer |
| **DB server** (`mobileapp-db`) | SSH **through** the app server (ProxyJump), private IP `<DB_PRIVATE_IP>` | PostgreSQL 16 |

Your administrator (Eric) will send you the two values in angle brackets, plus your user name.

---

## 1. Create your SSH key (once)

Access is by SSH key only. Passwords are disabled on both servers.

**macOS / Linux / WSL**
```bash
ssh-keygen -t ed25519 -a 100 -C "<your-name>-mobileapp" -f ~/.ssh/mobileapp_ed25519
```

**Windows (PowerShell, built-in OpenSSH)**
```powershell
ssh-keygen -t ed25519 -a 100 -C "<your-name>-mobileapp" -f $env:USERPROFILE\.ssh\mobileapp_ed25519
```

- **Set a passphrase** when asked. It protects the key if your laptop is lost.
- This creates two files. `mobileapp_ed25519` is your **private** key: never send it to anyone, never copy it to a
  server, never commit it. `mobileapp_ed25519.pub` is your **public** key.

## 2. Ask for access

Send Eric **only the public key**, the contents of `mobileapp_ed25519.pub` (one line starting with `ssh-ed25519`).
Tell him:
- your preferred user name (lowercase, for example `jsmith`)
- whether you need `sudo` on the app server
- whether you need a login on the DB server (most developers only need the database itself, see section 5)

Eric adds you and confirms when your account is ready. Changes take effect within minutes.

## 3. SSH config

Add this to `~/.ssh/config` (Windows: `C:\Users\<you>\.ssh\config`). Replace the placeholders.

```
Host mobileapp-app
    HostName <APP_SSH_IP>
    User <your-user>
    IdentityFile ~/.ssh/mobileapp_ed25519
    IdentitiesOnly yes
    ServerAliveInterval 60

Host mobileapp-db
    HostName <DB_PRIVATE_IP>
    User <your-user>
    IdentityFile ~/.ssh/mobileapp_ed25519
    IdentitiesOnly yes
    ProxyJump mobileapp-app
    ServerAliveInterval 60
```

Then connect:
```bash
ssh mobileapp-app          # app server
ssh mobileapp-db           # DB server, through the app server (only if you were given DB access)
```

The first time, SSH shows a host key fingerprint and asks you to confirm. Check it against the fingerprints Eric sends
you. If SSH ever warns that a host key **changed**, stop and tell Eric before you continue.

**ProxyJump** opens an encrypted tunnel through the app server to the DB server. Your private key stays on your laptop
and is used for both hops. **Never copy your private key to the app server**, and don't use agent forwarding (it's
disabled anyway).

Copy files with the same host names:
```bash
scp ./build.tar.gz mobileapp-app:~/
scp mobileapp-db:/tmp/report.csv .
```

## 4. Running the application

- The application must listen on **port `<APP_PORT>`** (default 8080) on the app server. It can bind to `0.0.0.0`:
  only the load balancer can reach that port (cloud firewall + host firewall).
- Public traffic arrives at `https://<APP_DOMAIN>` on the load balancer, which ends TLS, runs it through the web
  application firewall, and forwards plain HTTP to the app server on that port. **Don't** install a certificate or open
  443 on the server.
- The load balancer adds `X-Forwarded-For`, `X-Forwarded-Proto: https` and `X-Request-Id`. Use them for client IPs, for
  generating https links, and for log correlation.
- Health check: the load balancer checks that the port accepts connections. If Eric switches it to an HTTP check, your
  app must answer `GET /health` with 200.
- Run the app as a systemd service (not in a terminal you leave open), so it restarts after the nightly security
  reboot (around 04:00 UK time when a kernel update needs it).
- The firewall (WAF) blocks requests that look like attacks (SQL injection, script injection and so on) with a JSON
  **403**, and clients that send too many requests (default more than 600 a minute per IP) get a **429**. If you
  see legitimate requests blocked, send Eric the time, URL and `X-Request-Id`.

To test the app without going through the load balancer, use a tunnel from your laptop:
```bash
ssh -N -L 8080:localhost:<APP_PORT> mobileapp-app
# then open http://localhost:8080 locally
```

## 5. PostgreSQL

| | |
|---|---|
| Host | `<DB_HOSTNAME>` (private DNS) or `<DB_PRIVATE_IP>` |
| Port | 5432 |
| Database / user | `mobileapp` / `mobileapp` (password from Eric, delivered securely) |
| TLS | Required. Unencrypted connections are refused. |

**From the app server** (where the application runs), use a connection string like:
```
postgresql://mobileapp:<password>@<DB_HOSTNAME>:5432/mobileapp?sslmode=verify-full&sslrootcert=/etc/mobileapp/db-server-ca.crt
```
`verify-full` checks the server's certificate, which is the strongest setting. Use `sslmode=require` only if your driver
can't load the certificate file.

Quick test from the app server:
```bash
psql "host=<DB_HOSTNAME> dbname=mobileapp user=mobileapp sslmode=verify-full sslrootcert=/etc/mobileapp/db-server-ca.crt"
```

**From your laptop** (for a GUI such as DBeaver or pgAdmin), open a tunnel through the app server:
```bash
ssh -N -L 15432:<DB_PRIVATE_IP>:5432 mobileapp-app
```
Then connect your tool to `localhost:15432` with SSL mode `require`. Many GUIs can also do this themselves ("SSH tunnel"
setting: host `<APP_SSH_IP>`, your user, your key).

The database server accepts connections only from the app server's network. There's no other way in.

## 6. Rules

1. **One person, one account, one key.** Never share your account or key, and never use someone else's.
2. **Private keys never leave your device.** Don't put them on servers, in chat, email, tickets or repositories.
3. **Passphrase on your key.** Use `ssh-add` so you only type it once per session.
4. **Lost laptop or exposed key?** Tell Eric immediately so the key can be removed. Then create a new key.
5. **No secrets in Git.** Database passwords and API keys go in environment files or a secret store on the server with
   tight permissions (`chmod 600`), not in the repository.
6. **Don't change the security setup**: SSH configuration, firewall (`ufw`), fail2ban, PostgreSQL `pg_hba.conf`, users
   or sudoers. Ask Eric. Changes made by hand may be overwritten.
7. **Don't open ports or run services on public interfaces** other than the app port.
8. **Don't store personal or production data on your laptop** unless that's been agreed.
9. **Everything is logged**: SSH logins, sudo commands and network flows are recorded and reviewed.
10. When you leave the project, tell Eric so your access is removed.

## 7. Troubleshooting

| Symptom | What to do |
|---|---|
| `Permission denied (publickey)` | Check `IdentityFile` points to the right key and `User` is your user name. Run `ssh -v mobileapp-app` and send Eric the last 20 lines (they contain no secrets). |
| `Connection timed out` / `Connection refused` | Too many failed attempts get your IP blocked for an hour (longer if repeated). Wait, or try from another network, and tell Eric your public IP (`curl ifconfig.me`). |
| `ssh mobileapp-db` fails but `mobileapp-app` works | You may not have a DB server login (most developers don't need one). Use the tunnel in section 5 for the database itself. |
| `channel 0: open failed: administratively prohibited` | You tried to forward to a destination that isn't allowed. Only the DB server (22, 5432) and the app's own port are allowed. |
| psql: `SSL ... certificate verify failed` | Use the host name `<DB_HOSTNAME>` (not a different name) and the `sslrootcert` path above. |
| psql: `no pg_hba.conf entry` | You're connecting without TLS or from outside the app server. Use `sslmode=require` or stronger, and connect from the app server or through the tunnel. |
| Website returns 403 with `{"error":"request blocked"}` | The WAF blocked the request. Send Eric the time, URL and `X-Request-Id`. |
| Website returns 502 | The load balancer can't reach your app on `<APP_PORT>`. Check `sudo ss -ltnp` and the service status. |
