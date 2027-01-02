# Testing

```bash
bats -r test/
```

Needs [Podman](https://podman.io) and [Bats](https://bats-core.readthedocs.io). The suite runs the official validators on the config, each in a container: Butane and ignition-validate, the Quadlet generator, `nft -c`, and ShellCheck. It does not start any service.

CI runs the same command on every pull request. `lib/annotate.sh` turns failures into annotations on the PR.

These principles state **objectives**, not mechanics: how each one is met — which validator, which overlay, which runner — is a design choice to be weighed against them.

## Test only what the tools cannot prove

A test guards against a mistake the config still **allows**. The toolchain's own validators already check everything that can be checked statically — the cheap base of the test pyramid — so a test earns its keep only where no validator reaches: whether the parts **work together**. This leads to these objectives:

- **Let the tools validate**: The **official validators** as the static base, instead of hand-rolled checks that test the tools, not the config
- **Prefer declaration over verification**: Rule the mistake out by **design**, instead of guarding it with a test

## Resemble real use as closely as possible

The more a test resembles how the server is actually used, the more confidence it gives. Most bugs sit **between** the parts, and an imitation has its own behaviour there — it hides real bugs and adds new ones. This leads to these objectives:

- **Boot the real thing**: The real configuration through its **real interfaces**, instead of a model of the server — in the least fake environment that answers the question
- **Substitute only at the boundary**: What lies **outside** the server, instead of parts inside it
- **Make deviations visible**: Each unavoidable deviation in **one visible place**, so the list of what is **not** tested is complete

## Assert behaviour, not implementation

An expectation restated in the implementation's own terms tests nothing. A rule says what must hold for **every** service and covers a new one on the day it is added, where an example covers only what its author thought of. This leads to these objectives:

- **Black-box**: What a **user** or **systemd** observes, instead of what a file contains
- No **tautological tests**: The expectation in **different terms** than the implementation, instead of its own logic
- **Derive rules, not examples**: Cases and expectations taken from the **config itself**, stating what must hold for every service — including that re-applying the config changes nothing
- **Prove it can fail**: Break the config once and **see the test fail**, instead of trusting a test that has never failed

## Keep the harness smaller than the system

Test code ships nothing, yet must be read, debugged, and kept in step with production. This leads to these objectives:

- **Buy, don't build**: Tools with their own **documentation and maintainers**, instead of a framework of our own
- **Never reimplement production**: When a test needs a parser or a second start order, the **approach** is wrong
- **One command, nothing left behind**: The same command everywhere, **isolated** and **disposable**, instead of preparation and repair by hand
- **Adding a service adds no test code**: At most a sign-in test, instead of hooks and special cases in shared scripts
- **Simplicity over coverage**: A rare case left untested and **written down**, instead of a workaround harder to maintain than the bug is to fix
