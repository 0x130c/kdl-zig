# Benchmarks

So sánh kdl-zig với [kdl-rs](https://github.com/kdl-org/kdl-rs)
trên cùng một file KDL, đo bằng [poop](https://github.com/andrewrk/poop)

```sh
benchmarks/run.sh                      # mặc định: tests/benchmark/html-standard.kdl
benchmarks/run.sh path/to/file.kdl     # file tùy chọn
DURATION=120000 benchmarks/run.sh      # đo mỗi lệnh 2 phút cho σ nhỏ hơn
```

Yêu cầu: `zig`, `poop`, `cargo`. poop cần perf events
(`kernel.perf_event_paranoid <= 2`).

Hai trục đo, mỗi bên cùng dựng DOM format-preserving:

- `check` parse thuần (file → DOM rồi bỏ).
- `fmt` parse + emit giữ nguyên comment/format (poop tự nuốt stdout).

Harness Rust nằm trong `kdl-rs/`, mô phỏng đúng hai lệnh trên bằng crate `kdl` v6
với fallback KDL v1, giống chế độ tự nhận diện của kdl-zig.
