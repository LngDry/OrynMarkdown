/// The documents the demo plays. All of it is written for the demo. A
/// paragraph is one line here: a line break would be drawn as one.
enum Sample: String, CaseIterable, Identifiable {
    case overview
    case math
    case code
    case chinese
    case blocks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .math: "Math"
        case .code: "Code"
        case .chinese: "中文"
        case .blocks: "Content blocks"
        }
    }

    var markdown: String {
        switch self {
        case .overview: Self.overviewText
        case .math: Self.mathText
        case .code: Self.codeText
        case .chinese: Self.chineseText
        case .blocks: Self.blocksText
        }
    }

    private static let blocksText = #"""
    The three plans side by side:

    | Plan | Price | Share | Notes |
    | :--- | ---: | :---: | --- |
    | Basic | 9.90 | 25% | One seat |
    | Team | 1,280.00 | 60% | Billed yearly |
    | Enterprise | 24,500.00 | 15% | On request |

    The block below is a `bars` fence. The package knows nothing about it: the app registers the language and draws each line as it arrives.

    ```bars
    Basic, 25
    Team, 60
    Enterprise, 15
    ```

    A fence nobody registered is a code block, as always:

    ```json
    { "plan": "Team", "share": 60 }
    ```
    """#

    private static let overviewText = #"""
    # Streaming Markdown

    OrynMarkdown renders an answer **while it is still being written**. Text that is complete is drawn at once; an *unfinished* emphasis, link or formula waits until it closes, so nothing on screen has to be taken back.

    ## What it draws

    - Paragraphs with **strong**, *emphasis*, ~~strikethrough~~ and `inline code`
    - Links such as [the Swift website](https://www.swift.org)
    - Nested lists
      - an item inside an item
      - and another
    - Task lists
      - [x] parse the document
      - [ ] draw the next block

    > A quote can hold several lines.
    > It keeps its bar while the text grows.

    | Block | Streams in place | Notes |
    | --- | --- | --- |
    | Paragraph | Yes | Word by word |
    | Table | Yes | Rows appear as they arrive |
    | Code | Yes | Highlighted as it is written |
    | Display math | When closed | Drawn whole |

    ---

    Inline math like $e^{i\pi} + 1 = 0$ sits on the text's baseline.
    """#

    private static let mathText = #"""
    ## Formulas

    The quadratic formula gives the roots of $ax^2 + bx + c = 0$:

    $$
    x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}
    $$

    A piecewise function:

    \[
    f(x) = \begin{cases}
    x^2, & x \ge 0 \\
    -x, & x < 0
    \end{cases}
    \]

    A matrix and its determinant:

    $$
    A = \begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}, \qquad \det A = -2
    $$

    Sums and integrals: $\sum_{k=1}^{n} k = \frac{n(n+1)}{2}$ and $\int_0^1 x^2 \, dx = \frac{1}{3}$.

    While a formula is still being written, the text before it stays in place and the formula appears once it is complete.
    """#

    private static let codeText = #"""
    ## Code blocks

    Swift:

    ```swift
    struct Point: Hashable {
        var x: Double
        var y: Double

        func distance(to other: Point) -> Double {
            ((x - other.x) * (x - other.x) + (y - other.y) * (y - other.y)).squareRoot()
        }
    }
    ```

    Python:

    ```python
    def fibonacci(n: int) -> list[int]:
        values = [0, 1]
        while len(values) < n:
            values.append(values[-1] + values[-2])
        return values[:n]
    ```

    JSON:

    ```json
    {
      "name": "demo",
      "streaming": true,
      "blocks": ["paragraph", "table", "code"]
    }
    ```

    A block without a language is drawn as plain text:

    ```
    $ swift build
    Build complete!
    ```
    """#

    private static let chineseText = #"""
    # 流式渲染

    这段文字演示**中英文混排**：Markdown 一边写一边显示，已经写完的部分立即画出来，没写完的**加粗**、`代码`和公式会等到闭合以后再出现。

    ## 列表

    1. 第一项：解析文本
    2. 第二项：排版并绘制
    3. 第三项：公式 $a^2 + b^2 = c^2$

    - 无序列表
      - 嵌套的子项
      - 另一个子项

    ## 表格

    | 名称 | 说明 | 数量 |
    | --- | --- | --- |
    | 段落 | 逐词出现 | 3 |
    | 公式 | 写完后整体出现 | 2 |
    | 代码 | 边写边高亮 | 1 |

    > 引用块里也可以有公式：$\sqrt{2} \approx 1.414$。

    $$
    \lim_{n \to \infty} \left(1 + \frac{1}{n}\right)^n = e
    $$
    """#
}
