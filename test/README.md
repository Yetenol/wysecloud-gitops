# Testing

Needs [Podman](https://podman.io) and [Bats](https://bats-core.readthedocs.io), nothing else to set up:

```bash
bats -r test/                 # test everything
bats test/server.bats -f miniflux   # test one service
bash test/run.sh miniflux     # run one service and look at it in the browser, Ctrl-C removes it
```

`run.sh` boots the server, then prints a login code and a browser command. The command opens a separate Chrome (or Brave) profile in which `*.yetenol.de` is the test server instead of the real one. It trusts the test certificate, so use it for nothing else. Without an argument `run.sh` lists the services.

## How it works

`test/server/Containerfile` is the production OS, **Fedora CoreOS**, as a container with systemd, plus this repo's `etc/` and `usr/local/`. systemd starts the unmodified quadlets in there. Each test boots a new server with **one** service behind the real Traefik and Pocket ID, and checks that no unit failed, that the service answers on its public hostname with a valid certificate, and that sign-in works if there is a `test/lib/flow-<service>-login.sh`. The services come from the quadlets, so a new one is covered without a change here.

Everything that differs from production is in [`server/Containerfile`](server/Containerfile) and [`server/overlay/`](server/overlay).

**Not tested**: btrfs, SELinux, the firewall, the first boot with Ignition, hardware video, the offsite backup, and updating a running server.

To debug, open a shell while `run.sh` is running (it prints the command) and use `systemctl`, `journalctl` and `podman` as on the real server.

# Principles

## Resemble real use as closely as possible

Most bugs sit **between** the parts. An imitation behaves differently there, so it hides real bugs and adds new ones:

- **Boot the real thing**: The real config under the real **init system**, in the **lightest** environment that is **real enough** to answer the question
- **Substitute only at the boundary**: What lies **outside** the server (Let's Encrypt, DNS, GitHub), never the **reverse proxy** or **identity provider** inside it
- **Upgrade, don't just install**: Apply the change to a **running server with data**, as a deploy does, instead of only to an empty one
- **Make gaps visible**: Every deviation and untested case in **one place**, instead of a workaround harder to maintain than the bug is to fix

## The best test is made redundant by design

A test guards against a mistake the config still **allows**. First ask whether the **design** can rule it out; test only what remains:

- **Correct by construction**: **Declare** state, dependencies, and readiness, instead of scripting steps whose order needs testing
- **Make drift impossible**: State each fact **once** where the formats allow it, instead of testing that copies agree
- **Fail before deploy**: Let **official validators** reject an invalid config, instead of writing a test per mistake

## Assert behaviour, not implementation

A rule covers **every** service, including the next one; an example covers only what its author thought of:

- **Black-box**: What a **user** or **systemd** observes, instead of restating what a file contains
- **Derive the cases, state the rule**: Services and hostnames come from the **config**, the expectation from the **rule**
- **Test the refusal**: Who must **not** get in is refused, instead of only testing that sign-in works
- **Converge**: Applying the config a **second time** changes nothing
- **Prove it can fail**: Break the config once and **see the test fail** before trusting it

## Keep the harness smaller than the system

Test code ships nothing, yet must be maintained. A test that needs preparation is rarely run, and one that leaves traces is not trusted:

- **Buy, don't build**: Tools with their own **maintainers**; When a test needs a parser or its own start order, the **approach** is wrong
- **Clone and run**: One command to **test** and one to **run** the server in a browser, the same locally and in CI
- **Isolated and disposable**: Every **workspace** gets its own server and removes it on success, failure, and Ctrl-C
- **Explain the failure**: Name the failed **unit** and show its **log**, instead of requiring a rerun to investigate
