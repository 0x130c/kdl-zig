---
title: "Ngôn ngữ Tài liệu KDL"
abbrev: "KDL"
docname: draft-marchan-kdl2-latest
submissionType: independent
category: exp

ipr: none
area: General
venue:
  github: kdl-org/kdl
  home: https://kdl.dev/
workgroup: KDL Community
keyword:
  - Document-Language
  - Configuration

stand_alone: yes
smart_quotes: no
pi: [toc, sortrefs, symrefs]

author:
  - name: Katerina Zoé Marchán Salvá
    ins: K. Marchán
    organization: Microsoft
  - name: The KDL Contributors
    ins: KDL Contributors

normative:

informative:

--- abstract

KDL là một ngôn ngữ tài liệu hướng nút (node-oriented). Phạm vi và mục đích của nó
trùng lặp với XML, và ngữ nghĩa của nó cũng vậy ở nhiều điểm. Bạn có thể dùng KDL
vừa như một ngôn ngữ cấu hình, vừa như một định dạng trao đổi hoặc lưu trữ dữ liệu,
tùy theo lựa chọn của bạn.

Đây là đặc tả chính thức cho KDL, bao gồm mô hình dữ liệu dự kiến và ngữ pháp.

Tài liệu này mô tả một thay đổi nhỏ chưa phát hành của KDL. Để xem phiên bản
chính thức mới nhất của ngôn ngữ, xem tại https://kdl.dev/spec.

<!--
Tài liệu này mô tả KDL phiên bản KDL 2.0.0. Nó được phát hành vào 2024-12-21. Đây
là phiên bản ổn định mới nhất của ngôn ngữ, và sẽ chỉ được chỉnh sửa cho các thay
đổi nhỏ hoặc sửa lỗi chính.
-->

--- note_License

Tác phẩm này được cấp phép theo Creative Commons Attribution-ShareAlike 4.0
International. Để xem bản sao của giấy phép này, truy cập
https://creativecommons.org/licenses/by-sa/4.0/

--- middle

# Khả năng tương thích

KDL 2.0 được thiết kế sao cho với bất kỳ tài liệu KDL nào được viết theo [KDL
1.0](./SPEC_v1.md) hoặc KDL 2.0, việc phân tích cú pháp (parse) sẽ hoặc thất bại
hoàn toàn, hoặc nếu thành công, dữ liệu được biểu diễn bởi một trình phân tích
cú pháp v1 hoặc v2 sẽ giống hệt nhau. Điều này có nghĩa là có thể an toàn khi
dùng một chiến lược phân tích cú pháp dự phòng để hỗ trợ đồng thời cả v1 và v2.
Ví dụ, `node "foo"` là một node hợp lệ trong cả hai phiên bản, và nên được biểu
diễn giống hệt nhau bởi các trình phân tích cú pháp.

Một dấu hiệu phiên bản `/- kdl-version 2` (hoặc `1`) _CÓ THỂ_ được thêm vào đầu
một tài liệu KDL, có thể đứng trước bởi BOM, và các trình phân tích cú pháp
_CÓ THỂ_ dùng đó như một gợi ý về phiên bản để phân tích tài liệu.

# Giới thiệu

KDL là một ngôn ngữ tài liệu hướng nút (node-oriented). Phạm vi và mục đích của
nó trùng lặp với XML, và ngữ nghĩa của nó cũng vậy ở nhiều điểm. Bạn có thể dùng
KDL vừa như một ngôn ngữ cấu hình, vừa như một định dạng trao đổi hoặc lưu trữ
dữ liệu, tùy theo lựa chọn của bạn.

Phần lớn tài liệu này dành để mô tả chi tiết tất cả các Thành phần
({{components}}) của một tài liệu KDL. Cũng có một Ngữ pháp ({{full-grammar}})
súc tích hơn nhiều ở cuối tài liệu, bao quát hầu hết các quy tắc, với một số
ngoại lệ về ngữ nghĩa liên quan đến mô hình dữ liệu.

KDL được thiết kế để vừa dễ đọc, vừa dễ triển khai.

Trong tài liệu này, các tham chiếu đến "trái" hoặc "phải" chỉ các hướng trong
_luồng dữ liệu_ về phía đầu hoặc cuối, tương ứng; nói cách khác, đó là các hướng
nếu luồng dữ liệu chỉ là văn bản ASCII. Chúng không chỉ hướng viết của văn bản,
vốn có thể chảy theo bất kỳ hướng nào, tùy thuộc vào ký tự được sử dụng.

# Thành phần

## Tài liệu (Document)

Khái niệm cấp cao nhất của KDL là một Tài liệu (Document). Một Tài liệu được cấu
thành từ không hoặc nhiều Nút (Node) ({{node}}), được phân tách bằng dòng mới,
dấu chấm phẩy, và khoảng trắng, và cuối cùng kết thúc bởi một EOF.

Tất cả tài liệu KDL _PHẢI_ được mã hóa bằng UTF-8 và tuân thủ các đặc tả trong
tài liệu này.

### Ví dụ

Sau đây là một tài liệu gồm hai nút cấp cao nhất:

~~~kdl
foo {
    bar
}
baz
~~~

## Nút (Node)

Việc là một ngôn ngữ hướng nút có nghĩa là thành phần cốt lõi thực sự của bất kỳ
tài liệu KDL nào là "nút" (node). Mỗi nút phải có một tên, tên đó phải là một
Chuỗi (String) ({{string}}).

Tên có thể được đứng trước bởi một Chú thích Kiểu (Type Annotation)
({{type-annotation}}) để làm rõ thêm kiểu của nó, đặc biệt là trong quan hệ với
nút cha của nó. (Ví dụ, làm rõ rằng một nút con `date` cụ thể là dành cho ngày
_xuất bản_, chứ không phải ngày sửa đổi cuối cùng, với `(published)date`.)

Theo sau tên là không hoặc nhiều Đối số (Argument) ({{argument}}) hoặc Thuộc
tính (Property) ({{property}}), được phân tách bằng khoảng trắng ({{whitespace}})
hoặc một dấu tiếp tục dòng có gạch chéo (slash-escaped line continuation)
({{line-continuation}}). Đối số và Thuộc tính có thể được xen kẽ theo bất kỳ
thứ tự nào, giống như thường thấy với các tham số vị trí (positional arguments)
so với các tùy chọn (options) trong các công cụ dòng lệnh. Tổng hợp lại, Đối số
và Thuộc tính có thể được gọi chung là "Mục" (Entries).

Con (Children) ({{children-block}}) có thể được đặt sau tên và các Mục
(Entries) tùy chọn, có thể được phân tách bằng khoảng trắng hoặc một dấu tiếp
tục dòng có gạch chéo.

Đối số được sắp xếp thứ tự tương đối với nhau và thứ tự đó phải được giữ nguyên
để duy trì ngữ nghĩa. Thuộc tính nằm giữa các Đối số không ảnh hưởng đến thứ tự
Đối số.

Ngược lại, Thuộc tính _KHÔNG NÊN_ được giả định là xuất hiện theo một thứ tự
nhất định. Con ({{children-block}}) nên được sử dụng nếu cần biểu diễn một cấu
trúc dữ liệu khóa/giá trị nhạy cảm với thứ tự trong KDL. So sánh với việc các
đối tượng JSON giữ nguyên thứ tự khóa.

Nút _CÓ THỂ_ được đứng trước bởi Slashdash ({{slashdash-comments}}) để "chú
thích" (comment out) toàn bộ nút, bao gồm cả thuộc tính, đối số và con của nó,
và làm cho nó hoạt động như khoảng trắng thuần túy, ngay cả khi nó trải dài
trên nhiều dòng.

Cuối cùng, một nút được kết thúc bởi một trong các yếu tố sau: một Dòng mới
(Newline) ({{newline}}), một dấu chấm phẩy (`;`), phần kết thúc của khối con
của nút cha (`}`) hoặc phần kết thúc của tệp/luồng (một `EOF`).

### Ví dụ

~~~kdl
// `foo` sẽ có một danh sách giá trị Đối số giống như `[1, 3]`.
foo 1 key=val 3 {
    bar
    (role)baz 1 2
}
~~~

## Tiếp tục dòng (Line Continuation)

Tiếp tục dòng cho phép Nút ({{node}}) trải dài trên nhiều dòng.

Một tiếp tục dòng là một ký tự `\` theo sau bởi không hoặc nhiều mục khoảng
trắng (bao gồm cả chú thích nhiều dòng) và tùy chọn một chú thích một dòng. Nó
phải kết thúc bằng một Dòng mới ({{newline}}) (bao gồm cả Dòng mới là một phần
của chú thích một dòng).

Sau một tiếp tục dòng, việc xử lý một Nút có thể tiếp tục như bình thường.

### Ví dụ

~~~kdl
my-node 1 2 \  // chú thích được phép sau \
        3 4    // Đây mới thực sự là kết thúc của Nút.
~~~

## Thuộc tính (Property)

Một Thuộc tính (Property) là một cặp khóa/giá trị gắn với một Nút ({{node}}).
Một Thuộc tính được cấu thành từ một Chuỗi ({{string}}), theo ngay sau đó là một
dấu bằng (`=`, `U+003D`), rồi đến một Giá trị (Value) ({{value}}).

Thuộc tính nên được diễn giải từ trái sang phải, với các thuộc tính bên phải có
cùng tên sẽ ghi đè lên các thuộc tính trước đó. Nghĩa là:

~~~kdl
node a=1 a=2
~~~

Trong ví dụ này, giá trị `a` của nút phải là `2`, không phải `1`.

Không có đảm bảo nào khác về thứ tự mà người triển khai nên mong đợi. Các biểu
diễn được giải tuần tự hóa (deserialized) có thể lặp qua các thuộc tính theo
bất kỳ thứ tự nào và vẫn tuân thủ đặc tả.

Thuộc tính _CÓ THỂ_ được đứng trước bởi `/-` để "chú thích" toàn bộ token và
làm cho nó hoạt động như khoảng trắng thuần túy, ngay cả khi nó trải dài trên
nhiều dòng.

## Đối số (Argument)

Một Đối số (Argument) là một Giá trị ({{value}}) trần gắn với một Nút
({{node}}), không có khóa liên kết. Nó chia sẻ cùng một không gian với Thuộc
tính ({{property}}), và có thể được xen kẽ với chúng.

Một Nút có thể có bất kỳ số lượng Đối số nào, và nên được đánh giá từ trái sang
phải. Các triển khai KDL _PHẢI_ giữ nguyên thứ tự của các Đối số tương đối với
nhau (không tính Thuộc tính).

Đối số _CÓ THỂ_ được đứng trước bởi `/-` để "chú thích" toàn bộ token và làm
cho nó hoạt động như khoảng trắng thuần túy, ngay cả khi nó trải dài trên
nhiều dòng.

### Ví dụ

~~~kdl
my-node 1 2 3 a b c
~~~

## Khối con (Children Block)

Một khối con (children block) là một khối gồm các Nút ({{node}}), được bao
quanh bởi `{` và `}`. Chúng là một phần tùy chọn của các nút, và tạo ra một
cấu trúc phân cấp của các nút KDL.

Các quy tắc kết thúc nút thông thường vẫn áp dụng, có nghĩa là nhiều nút có thể
được đưa vào trong một khối con trên một dòng duy nhất, miễn là tất cả chúng
đều được kết thúc bằng `;`.

### Ví dụ

~~~kdl
parent {
    child1
    child2
}

parent { child1; child2 }
~~~

## Giá trị (Value)

Một giá trị (value) là một trong các loại sau: một Chuỗi (String) ({{string}}),
một Số (Number) ({{number}}), một Boolean ({{boolean}}), hoặc Null ({{null}}).

Giá trị _PHẢI_ là Đối số ({{argument}}) hoặc giá trị của Thuộc tính
({{property}}). Chỉ giá trị Chuỗi ({{string}}) mới được dùng làm tên Nút
({{node}}) hoặc khóa của Thuộc tính ({{property}}).

Giá trị (cả khi là đối số lẫn khi ở trong thuộc tính) _CÓ THỂ_ được đứng trước
bởi một Chú thích Kiểu (Type Annotation) duy nhất.

## Chú thích Kiểu (Type Annotation)

Một chú thích kiểu (type annotation) là một tiền tố cho bất kỳ Tên Nút
({{node}}) hoặc Giá trị ({{value}}) nào bao gồm một _gợi ý_ về kiểu mà giá trị
_dự định_ được xem như, hoặc như một _sự làm rõ theo ngữ cảnh cụ thể_ của kiểu
tổng quát hơn mà tên nút chỉ ra.

Chú thích kiểu được viết dưới dạng một cặp `(` và `)` với một Chuỗi
({{string}}) duy nhất bên trong. Nó có thể chứa Khoảng trắng sau `(` và trước
`)`, và có thể được tách khỏi đối tượng mục tiêu của nó bằng Khoảng trắng.

KDL không quy định bất kỳ hạn chế nào về những gì các triển khai có thể làm với
các chú thích này. Chúng được tự do bỏ qua, hoặc dùng chúng để đưa ra quyết
định về cách diễn giải một giá trị.

Ngoài ra, các chú thích kiểu sau CÓ THỂ được các trình phân tích cú pháp KDL
nhận biết và, nếu được sử dụng, NÊN diễn giải các kiểu này như sau:

### Chú thích Kiểu Dự trữ cho Số Không có Phần Thập phân:

Số nguyên có dấu với nhiều kích cỡ khác nhau (con số là kích thước bit):

- `i8`
- `i16`
- `i32`
- `i64`
- `i128`

Số nguyên không dấu với nhiều kích cỡ khác nhau (con số là kích thước bit):

- `u8`
- `u16`
- `u32`
- `u64`
- `u128`

Kiểu số nguyên phụ thuộc nền tảng (platform-dependent), cả có dấu và không dấu:

- `isize`
- `usize`

### Chú thích Kiểu Dự trữ cho Số Có Phần Thập phân:

Số dấu phẩy động IEEE 754, cả độ chính xác đơn (32) và kép (64):

- `f32`
- `f64`

Số dấu phẩy động thập phân IEEE 754-2008

- `decimal64`
- `decimal128`

### Chú thích Kiểu Dự trữ cho Chuỗi:

- `date-time`: định dạng ngày/giờ ISO8601.
- `time`: phần "Time" của ISO8601.
- `date`: phần "Date" của ISO8601.
- `duration`: định dạng khoảng thời gian (duration) ISO8601.
- `decimal`: định dạng chuỗi thập phân IEEE 754-2008.
- `currency`: mã tiền tệ ISO 4217.
- `country-2`: mã quốc gia ISO 3166-1 alpha-2.
- `country-3`: mã quốc gia ISO 3166-1 alpha-3.
- `country-subdivision`: mã phân khu quốc gia ISO 3166-2.
- `email`: địa chỉ email theo RFC5322.
- `idn-email`: địa chỉ email quốc tế hóa theo RFC6531.
- `hostname`: tên máy chủ internet theo RFC1123 (chỉ các đoạn ASCII).
- `idn-hostname`: tên máy chủ internet quốc tế hóa theo RFC5890
  (chỉ các đoạn ASCII có tiền tố "punycode" `xn--`, hoặc các đoạn không phải
  ASCII).
- `ipv4`: địa chỉ IPv4 dạng dotted-quad theo RFC2673.
- `ipv6`: địa chỉ IPv6 theo RFC2373.
- `url`: URI theo RFC3986.
- `url-reference`: Tham chiếu URI theo RFC3986.
- `irl`: Định danh Tài nguyên Quốc tế hóa (Internationalized Resource
  Identifier) theo RFC3987.
- `irl-reference`: Tham chiếu Định danh Tài nguyên Quốc tế hóa theo RFC3987.
- `url-template`: Mẫu URI (URI Template) theo RFC6570.
- `uuid`: UUID theo RFC4122.
- `regex`: Biểu thức chính quy (regular expression). Các mẫu cụ thể có thể phụ
  thuộc vào từng triển khai.
- `base64`: Một chuỗi mã hóa Base64, biểu thị dữ liệu nhị phân tùy ý.
- `base85`: Một chuỗi mã hóa
  [Ascii85](https://en.wikipedia.org/wiki/Ascii85), biểu thị dữ liệu nhị phân
  tùy ý.

### Ví dụ

~~~kdl
node (u8)123
node prop=(regex).*
(published)date "1970-01-01"
(contributor)person name="Foo McBar"
~~~

## Chuỗi (String)

Chuỗi trong KDL biểu diễn các Giá trị ({{value}}) văn bản UTF-8. Một Chuỗi có
thể là một Chuỗi Định danh (Identifier String) ({{identifier-string}}) (như
`foo`), một Chuỗi Có Dấu Ngoặc kép (Quoted String) ({{quoted-string}}) (như
`"foo"`) hoặc một Chuỗi Nhiều Dòng (Multi-Line String)
({{multi-line-string}}). Cả Chuỗi Có Dấu Ngoặc kép lẫn Chuỗi Nhiều Dòng đều có
biến thể Chuỗi Thô (Raw String) ({{raw-string}}) (như `#"foo"#`):

- Chuỗi Định danh cho phép bạn viết các chuỗi ngắn, "một từ" với cú pháp tối
  thiểu.
- Chuỗi Có Dấu Ngoặc kép cho phép bạn viết chuỗi "như bình thường", với khoảng
  trắng và các ký tự thoát (escapes).
- Chuỗi Nhiều Dòng cho phép bạn viết chuỗi trên nhiều dòng và với thụt lề
  (indentation) không phải là một phần của giá trị chuỗi.
- Chuỗi Thô không cho phép bất kỳ ký tự thoát nào, cho phép bạn không phải lo
  lắng về việc nội dung của chuỗi chứa thứ gì đó trông giống một ký tự thoát.

Chuỗi _PHẢI_ được biểu diễn dưới dạng giá trị UTF-8.

Chuỗi _KHÔNG ĐƯỢC_ chứa trực tiếp các điểm mã bị cấm theo nghĩa đen (disallowed
literal code points) ({{disallowed-literal-code-points}}). Chuỗi Có Dấu Ngoặc
kép và Chuỗi Nhiều Dòng có thể chứa các điểm mã này dưới dạng _giá trị_ bằng
cách biểu diễn chúng bằng ký tự thoát `\u{...}` tương ứng.

## Chuỗi Định danh (Identifier String)

Một Chuỗi Định danh (đôi khi được gọi đơn giản là "định danh"/"identifier")
được cấu thành từ bất kỳ [Giá trị Vô hướng
Unicode](https://unicode.org/glossary/#unicode_scalar_value) nào khác với các
ký tự không được ở vị trí đầu (non-initial characters)
({{non-initial-characters}}), theo sau bởi bất kỳ số lượng Giá trị Vô hướng
Unicode nào khác với các ký tự không phải định danh (non-identifier
characters) ({{non-identifier-characters}}).

Một số mẫu (pattern) nhất định bị cấm, để tránh nhầm lẫn với các giá trị khác:

- các định danh trông như bắt đầu bằng một Số ({{number}}) (như `1.0v2` hoặc
  `-1em`) hoặc mẫu "gần như một số" của dấu chấm thập phân không có chữ số dẫn
  đầu (như `.1`).
- các định danh là các từ khóa của ngôn ngữ (`inf`, `-inf`, `nan`, `true`,
  `false`, và `null`) mà không có `#` đứng trước.

Các định danh khớp với các mẫu này _PHẢI_ được coi là lỗi cú pháp; các giá trị
như vậy chỉ có thể được viết dưới dạng chuỗi có dấu ngoặc kép hoặc chuỗi thô.
Chi tiết chính xác của cú pháp định danh được quy định trong Ngữ pháp Đầy đủ ở
{{full-grammar}}.

### Ký tự không được ở vị trí đầu

Các ký tự sau không thể là ký tự đầu tiên trong một Chuỗi Định danh
({{identifier-string}}):

- Bất kỳ chữ số thập phân nào (0-9)
- Bất kỳ ký tự không phải định danh nào ({{non-identifier-characters}})

Ngoài ra, các ký tự đầu sau đây áp đặt giới hạn lên các ký tự tiếp theo:

- các ký tự `+` và `-` chỉ có thể được dùng làm ký tự đầu nếu ký tự thứ hai
  _không phải_ là chữ số. Nếu ký tự thứ hai là `.`, thì ký tự thứ ba _không
  được_ là chữ số.
- ký tự `.` chỉ có thể được dùng làm ký tự đầu nếu ký tự thứ hai _không phải_
  là chữ số.

Điều này cho phép các định danh trông giống như `--this` hoặc `.md`, và loại
bỏ sự mơ hồ khi một định danh trông giống một con số.

### Ký tự không phải định danh

Các ký tự sau không thể được sử dụng ở bất kỳ đâu trong một Chuỗi Định danh
({{identifier-string}}):

- Bất kỳ ký tự nào trong `(){}[]/\"#;=`
- Bất kỳ Khoảng trắng ({{whitespace}}) hoặc Dòng mới ({{newline}}) nào.
- Bất kỳ điểm mã bị cấm theo nghĩa đen nào
  ({{disallowed-literal-code-points}}) trong tài liệu KDL.

## Chuỗi Có Dấu Ngoặc kép (Quoted String)

Một Chuỗi Có Dấu Ngoặc kép được giới hạn bởi `"` ở hai phía của bất kỳ số
lượng ký tự chuỗi theo nghĩa đen nào, ngoại trừ `"` và `\` không được thoát.

Các ký tự Dòng mới ({{newline}}) theo nghĩa đen chỉ có thể được đưa vào nếu
chúng là Khoảng trắng Được Thoát (Escaped Whitespace)
({{escaped-whitespace}}), việc này sẽ loại bỏ chúng khỏi giá trị chuỗi. Để
thực sự đưa một dòng mới vào giá trị cần dùng một chuỗi thoát dòng mới, như
`\n`, hoặc dùng một Chuỗi Nhiều Dòng ({{multi-line-string}}) vốn thực sự được
thiết kế cho các chuỗi trải dài trên nhiều dòng.

Giống như Chuỗi Định danh, Chuỗi Có Dấu Ngoặc kép _KHÔNG ĐƯỢC_ chứa bất kỳ điểm
mã bị cấm theo nghĩa đen nào ({{disallowed-literal-code-points}}) dưới dạng
điểm mã trong phần thân của chúng.

Chuỗi Có Dấu Ngoặc kép có một biến thể Chuỗi Thô ({{raw-string}}), vốn không
cho phép các ký tự thoát.

### Ký tự thoát (Escapes)

Ngoài các điểm mã theo nghĩa đen, một số "ký tự thoát" (escapes) được hỗ trợ
trong Chuỗi Có Dấu Ngoặc kép. "Ký tự thoát" là ký tự `\` theo sau bởi một ký
tự khác, và được diễn giải như mô tả trong bảng sau:

| Tên                              | Ký tự thoát | Điểm mã   |
|-----------------------------------|--------|----------|
| Line Feed (Xuống dòng)            | `\n`   | `U+000A` |
| Carriage Return (Về đầu dòng)     | `\r`   | `U+000D` |
| Character Tabulation (Tab)        | `\t`   | `U+0009` |
| Reverse Solidus (Dấu gạch chéo ngược) | `\\` | `U+005C` |
| Quotation Mark (Dấu ngoặc kép)    | `\"`   | `U+0022` |
| Backspace                         | `\b`   | `U+0008` |
| Form Feed                         | `\f`   | `U+000C` |
| Space (Khoảng trắng)              | `\s`   | `U+0020` |
| Unicode Escape (Thoát Unicode)    | `\u{(1-6 ký tự hex)}` | Điểm mã được mô tả bởi các ký tự hex, miễn là nó biểu diễn một [Giá trị Vô hướng Unicode](https://unicode.org/glossary/#unicode_scalar_value) |
| Whitespace Escape (Thoát khoảng trắng) | Xem bên dưới | N/A |

#### Khoảng trắng Được Thoát (Escaped Whitespace)

Ngoài việc thoát các ký tự riêng lẻ, `\` cũng có thể thoát khoảng trắng. Khi
một `\` được theo sau bởi một hoặc nhiều ký tự khoảng trắng theo nghĩa đen, `\`
và toàn bộ khoảng trắng đó sẽ bị loại bỏ. Ví dụ,

~~~kdl
"Hello World"
~~~

và

~~~kdl
"Hello \    World"
~~~

có ngữ nghĩa giống hệt nhau. Xem khoảng trắng ({{whitespace}}) và dòng mới
({{newline}}) để biết cách khoảng trắng được định nghĩa.

Lưu ý rằng chỉ khoảng trắng theo nghĩa đen mới được thoát; các ký tự thoát
khoảng trắng (`\n` và tương tự) được giữ nguyên. Ví dụ, các chuỗi sau đều có
ngữ nghĩa giống hệt nhau:

~~~kdl
"Hello\       \nWorld"

    "Hello\n\
    World"

"Hello\nWorld"

"""
  Hello
  World
  """
~~~

#### Ký tự thoát không hợp lệ

Ngoại trừ những gì được mô tả trong bảng ký tự thoát ở trên, `\`
_KHÔNG ĐƯỢC_ đứng trước bất kỳ ký tự nào khác trong một chuỗi.

## Chuỗi Nhiều Dòng (Multi-line String)

Chuỗi Nhiều Dòng hỗ trợ nhiều dòng với các Dòng mới theo nghĩa đen, không
thoát. Chúng phải dùng một cú pháp nhiều dòng đặc biệt, và chúng tự động "bỏ
thụt lề" (dedent) giá trị chuỗi, cho phép giá trị của nó được thụt lề đến một
mức phù hợp về mặt hình ảnh theo mong muốn.

Một Chuỗi Nhiều Dòng được mở và đóng bởi _ba_ ký tự dấu ngoặc kép, như `"""`.
Dòng đầu tiên của nó _PHẢI_ bắt đầu ngay lập tức bằng một Dòng mới
({{newline}}) sau `"""` mở đầu. Dòng cuối cùng của nó _PHẢI_ chỉ chứa khoảng
trắng trước `"""` đóng lại. Tất cả các dòng ở giữa có chứa ký tự không phải
dòng mới, không phải khoảng trắng _PHẢI_ bắt đầu bằng _ít nhất_ đúng khoảng
trắng giống như dòng cuối cùng (khớp chính xác điểm mã, không chỉ đếm số lượng
hay "kích thước"); chúng có thể chứa thêm khoảng trắng sau tiền tố này. Các
dòng ở giữa có thể chứa dấu `"` không thoát (nhưng không được chứa `"""`
không thoát vì điều này sẽ đóng chuỗi lại).

Giá trị của Chuỗi Nhiều Dòng bỏ qua Dòng mới đầu tiên và cuối cùng, Khoảng
trắng của dòng cuối cùng, và tiền tố Khoảng trắng khớp trên tất cả các dòng
trung gian. Dòng mới đầu tiên và cuối cùng có thể là cùng một ký tự (nghĩa là,
chuỗi nhiều dòng rỗng là hợp lệ).

Nói cách khác, dòng cuối cùng quy định tiền tố khoảng trắng sẽ bị loại bỏ khỏi
tất cả các dòng khác.

Các dòng chỉ chứa khoảng trắng (nghĩa là, các dòng chỉ chứa ký tự khoảng trắng
theo nghĩa đen, không bao gồm các ký tự thoát khoảng trắng như `\t`) luôn biểu
diễn các dòng trống trong giá trị chuỗi, bất kể chúng chứa khoảng trắng gì
(nếu có). Chúng không cần phải bắt đầu bằng cùng tiền tố khoảng trắng như các
dòng khác; tất cả ký tự trên dòng đó đều bị bỏ qua.

Chuỗi Nhiều Dòng không bắt đầu ngay lập tức bằng một Dòng mới và có `"""` cuối
không được đứng trước bởi khoảng trắng tùy chọn và một Dòng mới là không hợp
lệ. Điều này cũng có nghĩa là `"""` không thể được dùng cho một Chuỗi một dòng
(ví dụ `"""foo"""`).

### Chuẩn hóa Dòng mới

Các chuỗi Dòng mới theo nghĩa đen trong Chuỗi Nhiều Dòng phải được chuẩn hóa
thành một `U+000A` (`LF`) duy nhất trong quá trình giải tuần tự hóa. Điều này
có nghĩa là, ví dụ, `CR LF` trở thành một `LF` duy nhất trong quá trình phân
tích cú pháp.

Việc chuẩn hóa này không áp dụng cho các Dòng mới không theo nghĩa đen được
nhập bằng các chuỗi thoát. Nghĩa là:

~~~kdl
multi-line """
    \r\n[CRLF]
    foo[CRLF]
    """
~~~

trở thành:

~~~kdl
single-line "\r\n\nfoo"
~~~

Để rõ ràng hơn: việc chuẩn hóa này áp dụng cho từng chuỗi Dòng mới riêng lẻ.
Nghĩa là, chuỗi theo nghĩa đen `CRLF CRLF` trở thành `LF LF`, không phải `LF`.

### Ví dụ

#### Chuỗi nhiều dòng có thụt lề

~~~kdl
multi-line """
        foo
    Đây là thụt lề cơ sở
            bar
    """
~~~

Giá trị chuỗi của ví dụ này sẽ là:

~~~
    foo
Đây là thụt lề cơ sở
        bar
~~~

tương đương với

~~~kdl
"    foo\nĐây là thụt lề cơ sở\n        bar"
~~~

khi được viết dưới dạng một chuỗi một dòng.

#### Thụt lề dòng cuối ngắn hơn

Nếu dòng cuối cùng không được thụt lề nhiều bằng, nó sẽ không bỏ thụt lề phần
còn lại nhiều như vậy:

~~~kdl
multi-line """
        foo
    Đây không còn ở mép trái nữa
            bar
  """
~~~

Giá trị chuỗi của ví dụ này sẽ là:

~~~
      foo
  Đây không còn ở mép trái nữa
          bar
~~~

Tương đương với

~~~kdl
"      foo\n  Đây không còn ở mép trái nữa\n          bar"
~~~

#### Dòng trống

Các dòng trống có thể chứa bất kỳ khoảng trắng nào, hoặc không có gì cả, và sẽ
được phản ánh dưới dạng trống trong giá trị:

~~~kdl
multi-line """
    Thụt lề một chút

    Một đoạn thụt lề thứ hai.
    """
~~~

Giá trị chuỗi của ví dụ này sẽ là:

~~~
Thụt lề một chút.

Một đoạn thụt lề thứ hai.
~~~

Tương đương với

~~~kdl
"Thụt lề một chút.\n\nMột đoạn thụt lề thứ hai."
~~~

#### Lỗi cú pháp

Các trường hợp sau đây gây ra **lỗi cú pháp**:

~~~kdl
multi-line """không thể là một dòng"""
~~~

~~~kdl
multi-line """
  dấu đóng có tiền tố không phải khoảng trắng"""
~~~

~~~kdl
multi-line """stuff
  """
~~~

~~~kdl
// Mọi dòng phải chia sẻ chính xác cùng một tiền tố với dòng đóng.
multi-line """[\n]
[tab]a[\n]
[space][space]b[\n]
[space][tab][\n]
[tab]"""
~~~

### Tương tác với Ký tự Thoát Khoảng trắng

Chuỗi nhiều dòng hỗ trợ cùng cơ chế thoát khoảng trắng như Chuỗi Có Dấu Ngoặc
kép.

Khi xử lý một Chuỗi Nhiều Dòng, các triển khai PHẢI bỏ thụt lề chuỗi _sau khi_
giải quyết tất cả các ký tự thoát khoảng trắng, nhưng _trước khi_ giải quyết
các ký tự thoát dấu gạch chéo ngược khác. Điều này có nghĩa là một ký tự thoát
khoảng trắng cố gắng thoát dòng mới và/hoặc tiền tố khoảng trắng của dòng cuối
cùng có thể không hợp lệ: nếu việc loại bỏ khoảng trắng đã thoát đặt `"""` đóng
trên một dòng có ký tự không phải khoảng trắng, ký tự thoát này không hợp lệ.

Ví dụ, ví dụ sau đây không hợp lệ:

~~~kdl
  """
  foo
  bar\
  """

  // tương đương với
  """
  foo
  bar"""
~~~

trong khi ví dụ sau đây được cho phép

~~~kdl
  """
  foo \
bar
  baz
  \   """

  // tương đương với
  """
  foo bar
  baz
  """
~~~

## Chuỗi Thô (Raw String)

Cả Chuỗi Có Dấu Ngoặc kép ({{quoted-string}}) và Chuỗi Nhiều Dòng
({{multi-line-string}}) đều có biến thể Chuỗi Thô, giống hệt về cú pháp ngoại
trừ việc chúng không hỗ trợ các ký tự thoát `\`. Điều này bao gồm cả ký tự
thoát tiếp tục dòng (`\` + khoảng trắng thu gọn thành không có gì). Mặt khác,
chúng chia sẻ cùng các thuộc tính như đối với các ký tự Dòng mới ({{newline}})
theo nghĩa đen, các quy tắc nhiều dòng, và yêu cầu biểu diễn UTF-8.

Các biến thể Chuỗi Thô được chỉ định bằng cách đặt trước dấu ngoặc kép mở đầu
của chuỗi bằng một hoặc nhiều ký tự `#`. Chuỗi sau đó được đóng lại bằng dấu
ngoặc kép đóng bình thường của nó, theo sau bởi một số lượng _khớp_ các ký tự
`#`. Điều này có nghĩa là chuỗi có thể chứa bất kỳ tổ hợp nào của các ký tự `"`
và `#` ngoại trừ dấu phân định đóng của nó (ví dụ, nếu một chuỗi thô bắt đầu
bằng `##"`, nó có thể chứa `"` hoặc `"#`, nhưng không phải `"##` hoặc `"###`).

Giống như các Chuỗi khác, Chuỗi Thô _KHÔNG ĐƯỢC_ chứa bất kỳ điểm mã bị cấm
theo nghĩa đen nào ({{disallowed-literal-code-points}}) dưới dạng điểm mã
trong phần thân của chúng. Không giống như Chuỗi Có Dấu Ngoặc kép, những điểm
mã này không thể đơn giản được thoát, và do đó không thể biểu diễn được khi
dùng Chuỗi Thô.

### Ví dụ

~~~kdl
just-escapes #"\n will be literal"#
~~~

Chuỗi này chứa các ký tự theo nghĩa đen `\n will be literal`.

~~~kdl
quotes-and-escapes ##"hello\n\r\asd"#world"##
~~~

Chuỗi này chứa các ký tự theo nghĩa đen `hello\n\r\asd"#world`

~~~kdl
raw-multi-line #"""
    Here's a """
        multiline string
        """
    without escapes.
    """#
~~~

Chuỗi này chứa giá trị

~~~
Here's a """
    multiline string
    """
without escapes.
~~~

hay nói cách khác, tương đương với

~~~kdl
"Here's a \"\"\"\n    multiline string\n    \"\"\"\nwithout escapes."
~~~

dưới dạng một Chuỗi Có Dấu Ngoặc kép.

## Số (Number)

Số trong KDL biểu diễn các Giá trị ({{value}}) dạng số. Không có sự phân biệt
mang tính logic trong KDL giữa số thực, số nguyên và số dấu phẩy động. Việc
xác định cách biểu diễn số của KDL tùy thuộc vào từng triển khai.

Có năm cú pháp cho Số: Từ khóa (Keyword), Thập phân (Decimal), Thập lục phân
(Hexadecimal), Bát phân (Octal), và Nhị phân (Binary).

- Tất cả các số không phải Từ khóa ({{keyword-numbers}}) có thể tùy chọn bắt
  đầu bằng một trong hai dấu `-` hoặc `+`, xác định chúng sẽ là số dương hay
  số âm.
- Số nhị phân bắt đầu bằng `0b` và chỉ cho phép `0` và `1` làm chữ số, có thể
  được phân tách bằng `_`. Chúng biểu diễn các số theo cơ số 2.
- Số bát phân bắt đầu bằng `0o` và chỉ cho phép các chữ số từ `0` đến `7`, có
  thể được phân tách bằng `_`. Chúng biểu diễn các số theo cơ số 8.
- Số thập lục phân bắt đầu bằng `0x` và cho phép các chữ số từ `0` đến `9`,
  cũng như các chữ cái từ `A` đến `F`, ở dạng chữ thường hoặc chữ hoa, có thể
  được phân tách bằng `_`. Chúng biểu diễn các số theo cơ số 16.
- Số thập phân đặc biệt hơn một chút:
  - Chúng không có tiền tố cơ số (radix).
  - Chúng dùng các chữ số từ `0` đến `9`, có thể được phân tách bằng `_`.
  - Chúng có thể tùy chọn bao gồm một dấu phân cách thập phân `.`, theo sau
    bởi nhiều chữ số hơn, cũng có thể được phân tách bằng `_`.
  - Chúng có thể tùy chọn được theo sau bởi `E` hoặc `e`, một dấu `-` hoặc `+`
    tùy chọn, và thêm các chữ số, để biểu diễn một giá trị số mũ.

Trong tất cả các trường hợp mà ở trên nói rằng các chữ số "có thể được phân
tách bằng `_`", điều này có nghĩa là giữa hai chữ số bất kỳ, hoặc sau các chữ
số, bất kỳ số lượng ký tự `_` liên tiếp nào cũng có thể xuất hiện. Dấu gạch
dưới không được phép xuất hiện *trước* các chữ số. Nghĩa là, `1___2` và
`12____` là hợp lệ (và cả hai đều tương đương với `12`), nhưng `_12` *không*
phải là một số hợp lệ (nó sẽ được phân tích như một chuỗi định danh), và
`0x_1a` cũng vậy (nó sẽ đơn giản là không hợp lệ).

Lưu ý rằng, tương tự như JSON và một số ngôn ngữ khác, các số không có chữ số
phần nguyên (như `.1`) là không hợp lệ. Chúng phải được viết với ít nhất một
chữ số phần nguyên, như `0.1`. (Các mẫu này cũng bị cấm trong Chuỗi Định danh
({{identifier-string}}), để tránh nhầm lẫn.)

### Số Từ khóa (Keyword Numbers)

Có ba số "từ khóa" đặc biệt được đưa vào KDL để đáp ứng việc sử dụng rộng rãi
của số dấu phẩy động [IEEE 754](https://en.wikipedia.org/wiki/IEEE_754):

- `#inf` - vô cực dương dấu phẩy động.
- `#-inf` - vô cực âm dấu phẩy động.
- `#nan` - NaN/Không phải là Số (Not a Number) dấu phẩy động.

Để đi kèm với điều này và ngăn ngừa các lỗi tiềm ẩn (foot guns), các Chuỗi
Định danh ({{identifier-string}}) trần `inf`, `-inf`, và `nan` được coi là các
định danh không hợp lệ và nên gây ra lỗi cú pháp.

Sự tồn tại của các từ khóa này không ngụ ý rằng bất kỳ số nào cũng phải được
biểu diễn dưới dạng số dấu phẩy động IEEE 754. Chúng chỉ đơn giản là để làm rõ
ràng và thuận tiện cho bất kỳ triển khai nào lựa chọn biểu diễn số của họ theo
cách này.

## Boolean

Một Giá trị ({{value}}) boolean là một trong hai ký hiệu `#true` hoặc
`#false`. Những giá trị này _NÊN_ được các triển khai biểu diễn bằng các giá
trị logic boolean, hoặc một dạng xấp xỉ của chúng.

### Ví dụ

~~~kdl
my-node #true value=#false
~~~

## Null

Ký hiệu `#null` biểu diễn một Giá trị ({{value}}) null. Việc quyết định cách
biểu diễn giá trị này tùy thuộc vào triển khai, nhưng nó thường biểu thị "sự
vắng mặt" của một giá trị.

### Ví dụ

~~~kdl
my-node #null key=#null
~~~

## Khoảng trắng (Whitespace)

Các ký tự sau nên được xem là [khoảng
trắng](https://www.unicode.org/Public/UCD/latest/ucd/PropList.txt) không phải
Dòng mới ({{newline}}):

| Tên                        | Điểm mã  |
| --------------------------- | -------- |
| Character Tabulation        | `U+0009` |
| Space                       | `U+0020` |
| No-Break Space               | `U+00A0` |
| Ogham Space Mark             | `U+1680` |
| En Quad                      | `U+2000` |
| Em Quad                      | `U+2001` |
| En Space                     | `U+2002` |
| Em Space                     | `U+2003` |
| Three-Per-Em Space           | `U+2004` |
| Four-Per-Em Space            | `U+2005` |
| Six-Per-Em Space             | `U+2006` |
| Figure Space                 | `U+2007` |
| Punctuation Space            | `U+2008` |
| Thin Space                   | `U+2009` |
| Hair Space                   | `U+200A` |
| Narrow No-Break Space        | `U+202F` |
| Medium Mathematical Space    | `U+205F` |
| Ideographic Space            | `U+3000` |

### Chú thích một dòng

Bất kỳ văn bản nào sau `//`, cho đến Dòng mới ({{newline}}) tiếp theo, đều
được "chú thích" (commented out), và được coi là Khoảng trắng ({{whitespace}}).

### Chú thích nhiều dòng

Ngoài chú thích một dòng dùng `//`, chú thích cũng có thể được bắt đầu bằng
`/*` và kết thúc bằng `*/`. Các chú thích này có thể trải dài trên nhiều dòng.
Chúng được phép ở tất cả các vị trí mà Khoảng trắng ({{whitespace}}) được phép
và có thể lồng nhau.

### Chú thích Slashdash

Cuối cùng, một loại chú thích đặc biệt gọi là "slashdash", được ký hiệu bằng
`/-`, có thể được dùng để chú thích toàn bộ các _thành phần_ của một tài liệu
KDL một cách logic, và làm cho các phần tử đó không được đưa vào như một phần
của dữ liệu tài liệu đã phân tích.

Chú thích Slashdash có thể được dùng trước các thành phần sau, bao gồm cả
trước chú thích kiểu của chúng, nếu có:

- Một Nút ({{node}}): toàn bộ Nút được xem như Khoảng trắng, bao gồm tất cả
  thuộc tính, đối số, và con.
- Một Đối số ({{argument}}): giá trị Đối số được xem như Khoảng trắng.
- Một khóa Thuộc tính ({{property}}): toàn bộ thuộc tính, bao gồm cả khóa và
  giá trị, được xem như Khoảng trắng. Việc chỉ slashdash giá trị của thuộc
  tính không được phép.
- Một Khối con ({{children-block}}): toàn bộ khối, bao gồm tất cả các con bên
  trong, được xem như Khoảng trắng. Chỉ các khối con khác, dù được slashdash
  hay không, mới có thể theo sau một khối con đã bị slashdash.

Một slashdash có thể được theo sau bởi bất kỳ lượng khoảng trắng nào, bao gồm
cả dòng mới và chú thích (ngoại trừ các slashdash khác), trước phần tử mà nó
chú thích.

## Dòng mới (Newline)

Các chuỗi ký tự sau [nên được xem là dòng
mới](https://www.unicode.org/versions/Unicode16.0.0/core-spec/chapter-5/#G41643):

| Viết tắt | Tên                          | Điểm mã             |
| ------- | ----------------------------- | ------------------- |
| CRLF    | Carriage Return và Line Feed  | `U+000D` + `U+000A` |
| CR      | Carriage Return                | `U+000D`            |
| LF      | Line Feed                      | `U+000A`            |
| NEL     | Next Line                      | `U+0085`            |
| VT      | Vertical tab                   | `U+000B`            |
| FF      | Form Feed                      | `U+000C`            |
| LS      | Line Separator                 | `U+2028`            |
| PS      | Paragraph Separator            | `U+2029`            |

Lưu ý rằng đối với mục đích của dòng mới, chuỗi cụ thể `CRLF` được coi là _một
dòng mới duy nhất_.

## Điểm mã Bị cấm theo Nghĩa đen (Disallowed Literal Code Points)

Các điểm mã sau không được xuất hiện theo nghĩa đen ở bất kỳ đâu trong tài
liệu. Chúng có thể được biểu diễn trong Chuỗi (nhưng không phải Chuỗi Thô)
bằng cách dùng Ký tự Thoát Unicode ({{escapes}}) (`\u{...}`, ngoại trừ các
điểm mã không phải Giá trị Vô hướng Unicode, vốn không thể được biểu diễn kể
cả bằng ký tự thoát).

- Các điểm mã `U+0000-0008` hoặc các điểm mã `U+000E-001F` (các ký tự điều
  khiển khác nhau).
- `U+007F` (ký tự điều khiển Delete).
- Bất kỳ điểm mã nào không phải là một [Giá trị Vô hướng
  Unicode](https://unicode.org/glossary/#unicode_scalar_value)
  (`U+D800-DFFF`).
- `U+200E-200F`, `U+202A-202E`, và `U+2066-2069`, các [ký tự "điều khiển hướng
  văn bản" (direction
  control)](https://www.w3.org/International/questions/qa-bidi-unicode-controls)
  của unicode
- `U+FEFF`, còn gọi là Zero-width Non-breaking Space (ZWNBSP)/Byte Order Mark
  (BOM), ngoại trừ khi nó là điểm mã đầu tiên trong một tài liệu.

# Ngữ pháp Đầy đủ (Full Grammar)

Đây là ngữ pháp chính thức đầy đủ cho KDL và nên được coi là có thẩm quyền nếu
có điều gì đó dường như không đồng nhất với phần văn bản ở trên. Cú pháp ngôn
ngữ ngữ pháp được định nghĩa trong {{grammar-language}}.

~~~abnf
document := bom? version? nodes

// Nodes
nodes := (line-space* node)* line-space*

base-node := slashdash? type? node-space* string
    (node-space* (node-space | slashdash) node-prop-or-arg)*
    // slashdashed node-children must always be after props and args.
    (node-space* slashdash node-children)*
    (node-space* node-children)?
    (node-space* slashdash node-children)*
    node-space*
node := base-node node-terminator
final-node := base-node node-terminator?

// Entries
node-prop-or-arg := prop | value
node-children := '{' nodes final-node? '}'
node-terminator := single-line-comment | newline | ';' | eof

prop := string node-space* '=' node-space* value
value := type? node-space* (string | number | keyword)
type := '(' node-space* string node-space* ')'

// Strings
string := identifier-string | quoted-string | raw-string ¶

identifier-string :=
    (unambiguous-ident | signed-ident | dotted-ident)
    - disallowed-keyword-identifiers
unambiguous-ident :=
    (identifier-char - digit - sign - '.') identifier-char*
signed-ident :=
    sign ((identifier-char - digit - '.') identifier-char*)?
dotted-ident :=
    sign? '.' ((identifier-char - digit) identifier-char*)?
identifier-char :=
    unicode - unicode-space - newline - [\\/(){};\[\]"#=]
    - disallowed-literal-code-points
disallowed-keyword-identifiers :=
    'true' | 'false' | 'null' | 'inf' | '-inf' | 'nan'

quoted-string :=
    '"' single-line-string-body '"' |
    '"""' newline
    (multi-line-string-body newline)?
    (unicode-space | ws-escape)* '"""'
single-line-string-body := (string-character - newline)*
multi-line-string-body := ('"' ^'"' | '""' ^'"' | string-character)*?
string-character :=
    '\\' (["\\bfnrts] |
    'u{' hex-unicode '}') |
    ws-escape |
    [^\\"] - disallowed-literal-code-points
ws-escape := '\\' (unicode-space | newline)+
hex-digit := [0-9a-fA-F]
hex-unicode := hex-digit{1, 6} - surrogate - above-max-scalar
surrogate := [0]{0, 2} [dD] [8-9a-fA-F] hex-digit{2}
//  U+D800-DFFF:         D   8          00
//                       D   F          FF
above-max-scalar = [2-9a-fA-F] hex-digit{5} |
    [1] [1-9a-fA-F] hex-digit{4}


raw-string := '#' raw-string-quotes '#' | '#' raw-string '#'
raw-string-quotes :=
    '"' single-line-raw-string-body '"' |
    '"""' newline
    (multi-line-raw-string-body newline)?
    unicode-space* '"""'
single-line-raw-string-body :=
    '' |
    (single-line-raw-string-char - '"')
        single-line-raw-string-char*? |
    '"' (single-line-raw-string-char - '"')
        single-line-raw-string-char*?
single-line-raw-string-char :=
    unicode - newline - disallowed-literal-code-points
multi-line-raw-string-body :=
    (unicode - disallowed-literal-code-points)*?

// Numbers
number := keyword-number | hex | octal | binary | decimal

decimal := sign? integer ('.' integer)? exponent?
exponent := ('e' | 'E') sign? integer
integer := digit (digit | '_')*
digit := [0-9]
sign := '+' | '-'

hex := sign? '0x' hex-digit (hex-digit | '_')*
octal := sign? '0o' [0-7] [0-7_]*
binary := sign? '0b' ('0' | '1') ('0' | '1' | '_')*

// Keywords and booleans.
keyword := boolean | '#null'
keyword-number := '#inf' | '#-inf' | '#nan'
boolean := '#true' | '#false'

// Specific code points
bom := '\u{FEFF}'
disallowed-literal-code-points :=
    See Table (Disallowed Literal Code Points)
unicode := Any Unicode Scalar Value
unicode-space := See Table
    (All White_Space unicode characters which are not `newline`)

// Comments
single-line-comment := '//' ^newline* (newline | eof)
multi-line-comment := '/*' commented-block
commented-block :=
    '*/' | (multi-line-comment | '*' | '/' | [^*/]+) commented-block
slashdash := '/-' line-space*

// Whitespace
ws := unicode-space | multi-line-comment
escline := '\\' ws* (single-line-comment | newline | eof)
newline := See Table (All Newline White_Space)
// Whitespace where newlines are allowed.
line-space := node-space | newline | single-line-comment
// Whitespace within nodes,
// where newline-ish things must be esclined.
node-space := ws* escline ws* | ws+

// Version marker
version :=
    '/-' unicode-space* 'kdl-version' unicode-space+ ('1' | '2')
    unicode-space* newline
~~~

## Ngôn ngữ Ngữ pháp (Grammar language)

Cú pháp ngôn ngữ ngữ pháp là sự kết hợp giữa ABNF với một chút "gia vị" của
regex. Cụ thể là:

- Dấu ngoặc đơn (`'`) được dùng để biểu thị văn bản theo nghĩa đen. `\` bên
  trong một chuỗi theo nghĩa đen được dùng để thoát các dấu ngoặc đơn khác, để
  khởi tạo các ký tự unicode dùng giá trị hex (`\u{FEFF}`), và để thoát chính
  `\` (`\\`).
- `*` được dùng cho "không hoặc nhiều", `+` được dùng cho "một hoặc nhiều", và
  `?` được dùng cho "không hoặc một". Theo ngữ nghĩa regex tiêu chuẩn, `*` và
  `+` là _tham lam_ (greedy); chúng khớp với càng nhiều thực thể càng tốt mà
  không làm khớp thất bại.
- `*?` (chỉ được dùng trong chuỗi thô) biểu thị một khớp _không tham lam_
  (non-greedy); nó khớp với càng _ít_ thực thể càng tốt mà không làm khớp thất
  bại.
- `¶` là một _điểm cắt_ (cut point). Nó luôn khớp và không tiêu thụ ký tự nào,
  nhưng một khi đã khớp, trình phân tích cú pháp không được phép quay lui
  (backtrack) qua điểm đó trong nguồn. Nếu một trình phân tích cú pháp sẽ tua
  lại qua điểm cắt, nó phải làm cho toàn bộ quá trình phân tích thất bại, như
  thể nó đã hết các lựa chọn. (Điều này chỉ được dùng với sản xuất
  (production) `raw-string`, để đảm bảo thực thể đầu tiên của chuỗi dấu ngoặc
  đóng thích hợp được đảm bảo là kết thúc của chuỗi thô, thay vì cho phép nó có
  khả năng tiêu thụ thêm phần tài liệu một cách không mong muốn.)
- `()` có thể được dùng để nhóm các khớp phải được khớp cùng nhau.
- `a | b` nghĩa là `a hoặc b`, bất kỳ cái nào khớp trước. Nếu nhiều mục đứng
  trước một `|`, chúng là một nhóm duy nhất. `a b c | d` tương đương với
  `(a b c) | d`.
- `[]` được dùng cho các khớp ký tự kiểu regex, trong đó bất kỳ ký tự nào giữa
  các dấu ngoặc vuông sẽ là một khớp đơn. `\` được dùng để thoát `\`, `[`, và
  `]`. Chúng cũng hỗ trợ các khoảng ký tự (`0-9`), và phủ định (`^`)
- `-` được dùng cho "ngoại trừ" hoặc "trừ đi" bất cứ điều gì theo sau nó. Ví
  dụ, `a - 'x'` nghĩa là "bất kỳ `a` nào, ngoại trừ thứ gì đó khớp với ký tự
  `'x'`".
- Tiền tố `^` nghĩa là "thứ gì đó không khớp với" bất cứ điều gì theo sau nó.
  Ví dụ, `^foo` nghĩa là "phải không khớp với `foo`".
- Một định nghĩa đơn lẻ có thể được chia trên nhiều dòng. Dòng mới được xử lý
  như dấu cách.
- `//` theo sau bởi văn bản trên cùng một dòng được dùng làm cú pháp chú
  thích.
