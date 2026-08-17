# kdl-zig

KDL v2 parser, mutable DOM, and formatter with strict KDL v1 fallback and
cross-version migration.

```zig
var doc = try kdl.parseFromSlice(gpa, source, .{}); // marker, v2, then v1
defer doc.deinit();

doc.version = .v2; // migrate when formatting
const output = try doc.formatAlloc(gpa, .{});
```

The CLI supports validation and formatting:

```sh
zig build run -- check config.kdl
zig build run -- fmt config.kdl
zig build run -- fmt --canonical config.kdl
zig build run -- fmt --to-v2 config.kdl
zig build run -- query 'dependencies > *' config.kdl
zig build run -- query --with-ancestors 'dependencies sqlite' config.kdl
zig build run -- query 'server:has(> route[method=POST])' config.kdl
```

Query selectors support node names, `*`, direct-child `>`, descendant
whitespace, property filters (`[key]` and `[key=value]`), unions with `,`, and
relative `:has(...)`. Inside `:has`, a leading `>` requires a direct child;
otherwise descendants are searched. Unions and nested `:has` expressions
inside `:has(...)` are not supported.

The CLI can also render a JSON node tree (`[{ "name", "args", "props",
"children" }]`) as canonical KDL, which is what the Nix settings format below
builds on:

```sh
echo '[{"name":"server","args":["web-01"],"props":{"port":8080}}]' \
  | zig build run -- from-json -              # server web-01 port=8080
zig build run -- from-json --version 1 ir.json
```

A present `"children"` means the node has a block, empty array included:
`{"name":"a","children":[]}` renders as `a {}`, leaving the field out renders
`a`. Only KDL v1 keeps the distinction — canonical v2 drops empty blocks, as the
spec's own test suite requires.

Use `zig build test` to run module tests plus the vendored KDL v1 and v2
conformance suites, round-trip checks, allocation-failure tests, and fuzz
smoke tests.

## Nix settings format (`formats.kdl`)

`nix/formats.nix` provides a `pkgs.formats.*`-style settings format for NixOS
modules. It is IFD-free: Nix lowers the attrset to a JSON node tree at eval
time and `kdl from-json` renders it at build time.

```nix
formats = import ./nix/formats.nix {
  inherit lib pkgs;
  kdl = kdl-zig-package; # e.g. self.packages.${system}.default
};
settingsFormat = formats.kdl { version = 2; }; # version defaults to 2

# In a module:
options.programs.foo.settings = lib.mkOption {
  type = settingsFormat.type;
  default = { };
};
config.xdg.configFile."foo/config.kdl".source =
  settingsFormat.generate "config.kdl" cfg.settings;
```

Mapping conventions (see `nix/formats.nix` for the full reference):

```nix
{
  theme = "dark";                              # theme dark
  size = [ 800 600 ];                          # size 800 600
  prefer-no-csd = [ ];                         # prefer-no-csd  (bare node)
  default-column-width = { };                  # default-column-width {}  (empty block, v1)
  missing = null;                              # missing #null
  output = {                                   # output HDMI-1 scale=2.0 { mode "1920x1080" }
    _.args = [ "HDMI-1" ];
    _.props.scale = 2.0;
    mode = "1920x1080"; # Cannot mix with _.children
  };
  window-rule = [ { match = "a"; } { match = "b"; } ]; # repeated node
  spawn-at-startup = [ [ "waybar" ] [ "mako" ] ];      # repeated, args only
  binds._.children = [ { z = 1; } { a = 2; } ]; # ordered children
  environment._JAVA_AWT_WM_NONREPARENTING = "1"; # any node name, verbatim
}
```

Plain keys in a body are emitted sorted by name; use `_.children` when sibling
order matters.

The only reserved key is `_` itself, and it must be an attrset carrying at least
one of `args`/`props`/`children` — every other shape of `_` is an error rather
than a node named `_`. That leaves every other node name usable verbatim,
including names starting with `_`. The convention's former names (`_args`,
`_props`, `_children`) are rejected with a pointer to their replacement, so a
config that predates the change fails instead of quietly emitting `_args "tv"`
as a real node.

An attrset body distinguishes empty from absent: `foo = { }` is `foo {}` while
`foo = [ ]` stays the bare `foo` — a distinction niri makes and canonical KDL v2
does not, so it only survives at `version = 1`.

To wire the tests into the flake: `checks.<system>.formats = import
./nix/formats-tests.nix { ... };` with the same arguments as `formats.nix`.
