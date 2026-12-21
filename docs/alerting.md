# Alerting: Telegram, healthchecks.io and the secret files

Alerts go from Prometheus to Alertmanager on **monitoring**. The **Watchdog** pings healthchecks.io every minute, so healthchecks.io raises the alarm when monitoring itself can't. The spec is #36.

## Telegram group and healthchecks.io

- One Telegram **supergroup** holds both senders: the Alertmanager bot and healthchecks.io's own bot. Create it as a supergroup straight away: Telegram gives a group a new chat ID when it gets upgraded later, and the chat-ID file would then be wrong.
- Never mute, archive or leave the group: it's the one thing both alert paths share.
- healthchecks.io check "homelab-watchdog": period 1 minute, grace 5 minutes, Telegram integration connected to the group.

## Secret files

They live in `/opt/monitoring/core/secrets/` on **monitoring**, are mounted read-only at `/run/secrets` in Alertmanager, and never go in Git (the folder is git-ignored) or in `.env`. Deploys never touch them: the rsync doesn't delete and the folder isn't in the repo.

| File | Content |
|---|---|
| `telegram_bot_token` | the Alertmanager bot's token, from @BotFather |
| `telegram_chat_id` | the group's chat ID: negative, `-100…` for a supergroup. Post in the group, then read it from `https://api.telegram.org/bot<token>/getUpdates` |
| `healthchecks_ping_url` | the check's ping URL, `https://hc-ping.com/<uuid>` |
| `healthchecks_fail_url` | the same URL with `/fail` |

Each file holds only the raw value on one line: no `KEY=`, no quotes. Alertmanager runs as `nobody`, so the folder is `65534:65534` mode `0500` and the files `0400`.

Create them, or replace one, on **monitoring** in bash (the values aren't echoed or kept in the shell history):

```bash
sudo install -d -o 65534 -g 65534 -m 0500 /opt/monitoring/core/secrets
for f in telegram_bot_token telegram_chat_id healthchecks_ping_url healthchecks_fail_url; do
  read -rsp "$f: " v; echo
  printf '%s' "$v" | sudo install -o 65534 -g 65534 -m 0400 /dev/stdin "/opt/monitoring/core/secrets/$f"
done
unset v
sudo -u nobody sh -c 'for f in /opt/monitoring/core/secrets/*; do test -r "$f" && echo "ok $f"; done'
```

After changing a file, restart Alertmanager (`docker restart alertmanager`) so no old value lingers.

## Routing

| Alert | Goes to | Repeats |
|---|---|---|
| `Watchdog` | healthchecks.io ping URL only | every minute |

## Tests

- `prometheus/rules/<area>.rules.yml` each need an `<area>.test.yml` beside them (promtool); CI fails a rules file without one.
- `alertmanager/routes.test` lists routing cases (amtool); only an exact receiver match passes.

## Live checks

- healthchecks.io stays green after a deploy.
- Stop Alertmanager: a healthchecks.io message arrives within about 6 minutes.
