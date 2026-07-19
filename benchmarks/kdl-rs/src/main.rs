//! Harness bench cho kdl-rs, mô phỏng CLI `kdl check`/`kdl fmt` để so sánh
//! công bằng: cùng đọc file, cùng dựng DOM format-preserving.
use kdl::KdlDocument;
use std::io::Write;

fn parse_document(source: &str) -> KdlDocument {
    source.parse().expect("parse KDL")
}

fn main() {
    let mut args = std::env::args().skip(1);
    let cmd = args.next().expect("usage: kdl-rs-bench <check|fmt> <file>");
    let path = args.next().expect("usage: kdl-rs-bench <check|fmt> <file>");
    let source = std::fs::read_to_string(&path).expect("read file");
    let doc = parse_document(&source);
    match cmd.as_str() {
        "check" => {
            // Giữ doc sống đến hết scope để MaxRSS phản ánh cả DOM,
            // tương đương `kdl check`.
            std::hint::black_box(&doc);
        }
        "fmt" => {
            let out = doc.to_string();
            let stdout = std::io::stdout();
            let mut lock = stdout.lock();
            lock.write_all(out.as_bytes()).expect("write");
        }
        _ => panic!("unknown command: {cmd}"),
    }
}

#[cfg(test)]
mod tests {
    use super::parse_document;

    #[test]
    fn parses_kdl_v1_and_v2() {
        parse_document("node true null\n");
        parse_document("node #true #null\n");
    }
}
