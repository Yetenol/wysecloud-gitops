# Testing

```bash
bats -r test/
```

Needs [Podman](https://podman.io) and [Bats](https://bats-core.readthedocs.io). The suite runs the official validators on the config, each in a container: Butane and ignition-validate, the Quadlet generator, `nft -c`, and ShellCheck. It does not start any service.

CI runs the same command on every pull request. `lib/annotate.sh` turns failures into annotations on the PR.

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
