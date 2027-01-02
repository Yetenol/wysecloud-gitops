# Testing

```bash
bats -r test/
```

Needs [Podman](https://podman.io) and [Bats](https://bats-core.readthedocs.io). The suite runs the official validators on the config, each in a container: Butane and ignition-validate, the Quadlet generator, `nft -c`, and ShellCheck. It does not start any service.

CI runs the same command on every pull request. `lib/annotate.sh` turns failures into annotations on the PR.
