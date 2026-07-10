# Test cho nix/formats.nix: build derivation này thành công nghĩa là mọi ca
# golden khớp và mọi ca lỗi đều throw đúng chỗ.
#
#     nix-build -E 'với pkgs + package kdl' ./nix/formats-tests.nix
#
# Wire vào flake: checks.<system>.formats = import ./nix/formats-tests.nix {
#   inherit (pkgs) lib; inherit pkgs; kdl = self.packages.<system>.default; };
{ lib, pkgs, kdl }:
let
  formats = import ./formats.nix { inherit lib pkgs kdl; };
  fmt = formats.kdl { };
  fmtV1 = formats.kdl { version = 1; };

  # ── Ca golden: generate rồi diff với text kỳ vọng ──
  cases = [
    {
      name = "co-ban";
      format = fmt;
      value = {
        theme = "dark";
        size = [ 800 600 ];
        prefer-no-csd = [ ];
        opacity = 0.5;
        missing = null;
        active = true;
      };
      expected = ''
        active #true
        missing #null
        opacity 0.5
        prefer-no-csd
        size 800 600
        theme dark
      '';
    }
    {
      name = "node-du-thanh-phan";
      format = fmt;
      value = {
        output = {
          _.args = [ "HDMI-1" ];
          _.props = {
            scale = 2;
            mode = "1920x1080";
          };
          position = {
            x = 0;
            y = 0;
          };
        };
      };
      expected = ''
        output HDMI-1 mode="1920x1080" scale=2 {
            position {
                x 0
                y 0
            }
        }
      '';
    }
    {
      name = "node-lap";
      format = fmt;
      value = {
        window-rule = [
          {
            match = "firefox";
            opacity = 0.9;
          }
          { match = "kitty"; }
        ];
        spawn-at-startup = [
          [ "waybar" ]
          [ "mako" "--config" "x" ]
        ];
      };
      expected = ''
        spawn-at-startup waybar
        spawn-at-startup mako --config x
        window-rule {
            match firefox
            opacity 0.9
        }
        window-rule {
            match kitty
        }
      '';
    }
    {
      name = "thu-tu-children";
      format = fmt;
      value = {
        binds = {
          _.children = [
            { z = 1; }
            { a = 2; }
          ];
        };
      };
      expected = ''
        binds {
            z 1
            a 2
        }
      '';
    }
    {
      name = "escaping";
      format = fmt;
      value = {
        "tên có dấu cách" = "giá trị \"nháy\"";
        multiline = "hai\ndòng";
      };
      expected = ''
        multiline "hai\ndòng"
        "tên có dấu cách" "giá trị \"nháy\""
      '';
    }
    {
      name = "kdl-v1";
      format = fmtV1;
      value = {
        flags = [
          true
          false
          null
        ];
      };
      expected = ''
        flags true false null
      '';
    }
    {
      # Chỉ đúng key `_` bị chiếm, nên tên node bắt đầu bằng `_` viết nguyên văn.
      name = "ten-node-bat-dau-bang-gach-duoi";
      format = fmt;
      value = {
        environment = {
          _JAVA_AWT_WM_NONREPARENTING = "1";
          QT_QPA_PLATFORM = "wayland";
        };
      };
      expected = ''
        environment {
            QT_QPA_PLATFORM wayland
            _JAVA_AWT_WM_NONREPARENTING "1"
        }
      '';
    }
    {
      # Block rỗng chỉ giữ được ở v1 — canonical v2 bỏ `{}` đi (xem
      # tests/upstream/test_cases/expected_kdl/empty_child.kdl).
      name = "block-rong-v1";
      format = fmtV1;
      value = {
        default-column-width = { };
        prefer-no-csd = [ ];
        window-rule = {
          match._.props.app-id = "^foot$";
          default-column-width = { };
        };
      };
      expected = ''
        default-column-width {
        }
        prefer-no-csd
        window-rule {
            default-column-width {
            }
            match app-id="^foot$"
        }
      '';
    }
  ];

  # ── Ca lỗi: eval phải throw ──
  # Ép throw sâu bằng cách force attr `ir` (JSON IR) của derivation generate.
  expectThrow =
    name: value:
    let
      forced = builtins.tryEval (builtins.deepSeq (fmt.generate "${name}.kdl" value).ir true);
    in
    lib.assertMsg (!forced.success) "failure case `${name}` should have thrown";

  evalChecksPass = lib.all (x: x) [
    (expectThrow "list-tron-lan" { k = [ 1 { a = 2; } ]; })
    (expectThrow "list-long-qua-sau" { k = [ [ [ 1 ] ] ]; })
    (expectThrow "children-tron-key-thuong" {
      k = {
        _.children = [ { a = 1; } ];
        b = 2;
      };
    })
    (expectThrow "args-khong-phai-list" { k = { _.args = 1; }; })
    (expectThrow "prop-khong-scalar" { k = { _.props = { p = [ 1 ]; }; }; })
    (expectThrow "args-phan-tu-khong-scalar" { k = { _.args = [ { a = 1; } ]; }; })
    (expectThrow "document-co-args" { _.args = [ 1 ]; })
    # `_` là convention chứ không bao giờ là node name: mọi dạng khác đều lỗi.
    (expectThrow "convention-key-la" { k = { _.arg = [ 1 ]; }; })
    (expectThrow "convention-rong" { k = { _ = { }; }; })
    (expectThrow "convention-khong-phai-attrset" { k = { _ = 1; }; })
    (expectThrow "convention-la-node" { _ = "x"; })
    # Convention cũ bị từ chối kèm chỉ dẫn thay vì emit node `_args "tv"`.
    (expectThrow "convention-cu-args" { k = { _args = [ "tv" ]; }; })
    (expectThrow "convention-cu-props" { k = { _props = { a = 1; }; }; })
    (expectThrow "convention-cu-children" { k = { _children = [ { a = 1; } ]; }; })
    (expectThrow "children-phan-tu-co-args" { k = { _.children = [ { _.args = [ 1 ]; } ]; }; })
    (lib.assertMsg (!(builtins.tryEval (formats.kdl { version = 3; }).type).success)
      "version = 3 should have thrown"
    )
  ];
in
assert evalChecksPass;
pkgs.runCommand "kdl-formats-tests" { } (
  lib.concatMapStrings (c: ''
    diff -u ${pkgs.writeText "${c.name}.expected" c.expected} ${c.format.generate "${c.name}.kdl" c.value}
  '') cases
  + ''
    touch $out
  ''
)
