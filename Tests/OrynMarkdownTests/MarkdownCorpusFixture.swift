import Foundation

/// One answer of the Markdown corpus: a name to read a diff by, and the exact
/// source a provider would have sent.
///
/// The shapes here are the ones that have actually broken, each a shape
/// that once broke, named for that shape. Add a case when a new shape breaks;
/// removing one removes its regression cover.
struct MarkdownCorpusAnswer {
    let name: String
    let markdown: String
}

enum MarkdownCorpusFixture {
    static let answers: [MarkdownCorpusAnswer] = [
        MarkdownCorpusAnswer(
            name: "code-blank-line-indentation",
            markdown: """
            示例：

            ```cpp
            int main() {
                int a = 0;

                for (int i = 0; i < 3; ++i) {
                    a += i;
                }

                return a;
            }
            ```

            后文。
            """
        ),
        MarkdownCorpusAnswer(
            name: "code-with-entities-and-tags",
            markdown: """
            说明：

            ```cpp
            std::atomic<int> a(0);
            std::atomic_store(&a, 10);
            if (a < b && c) { emit("<br>"); }
            ```

            后文。
            """
        ),
        MarkdownCorpusAnswer(
            name: "code-html-break-inside-fence",
            markdown: """
            ```python
            # 输出问候<br>name = "Alice"<br />print(name)
            ```
            """
        ),
        MarkdownCorpusAnswer(
            name: "table-escaped-pipe",
            markdown: """
            | 函数 | 等价操作 |
            |------|----------|
            | `fetch_and(n)` | `x &= n`，返回旧值 |
            | `fetch_or(n)` | `x \\|= n`，返回旧值 |
            """
        ),
        MarkdownCorpusAnswer(
            name: "table-unescaped-pipe-in-code",
            markdown: """
            | 原子操作 | 等价操作 |
            | --- | --- |
            | `fetch_or(n)` | `x |= n`（返回旧值） |
            | `operator++` / `operator--` | 前置/后置自增自减 |
            """
        ),
        MarkdownCorpusAnswer(
            name: "table-comparison-and-formula",
            markdown: """
            | 特性 | 原子操作 | 互斥锁 |
            |---|---|---|
            | 复杂度 | $O(1)$ | 需要理解内存序 |
            | 阻塞行为 | 非阻塞 | 阻塞（线程休眠） |
            """
        ),
        MarkdownCorpusAnswer(
            name: "headings-and-inline-code",
            markdown: """
            # C++ 中 `std::atomic` 的详细介绍

            ## 一、什么是 `std::atomic`

            ### `std::atomic_ref`

            C++20 引入 `std::atomic_ref`，可以对非原子对象临时进行原子操作。
            """
        ),
        MarkdownCorpusAnswer(
            name: "list-labels-and-inline-code",
            markdown: """
            要点：

            - **`compare_exchange_strong`：** 不做伪失败，性能略差。
            - 模板允许编写与类型无关的代码，如 `template<typename T>`、`auto&&`。
            - 普通条目，含 `std::vector<int>` 与 `a && b`。
            """
        ),
        MarkdownCorpusAnswer(
            name: "quote-with-inline-code",
            markdown: """
            > 提示：`memory_order_relaxed` 只保证原子性，不保证顺序。
            > 第二行引用。
            """
        ),
        MarkdownCorpusAnswer(
            name: "inline-math-and-prices",
            markdown: """
            复杂度为 $O(n \\log n)$，空间 $O(1)$；函数 $f(x)$ 连续，区间 $[a, b]$ 上成立。

            每月 $10，节省 $5，$15.00/百万 tokens。
            """
        ),
        MarkdownCorpusAnswer(
            name: "unclosed-single-dollar-formulas",
            markdown: """
            复杂度为 $O(n \\log n)$，空间 $O(1)$。

            函数 $f(x)$ 连续，区间 $[a, b]$ 上成立，概率 $P(A|B)$ 已知。

            比例 $\\frac{a}{b}$，求和 $\\sum_{i=1}^{n} i$，集合 $\\{1, 2\\}$。
            """
        ),
        MarkdownCorpusAnswer(
            name: "align-star-derivation",  // Grok 4.5, 2026-10-09
            markdown: """
            Split the input into even- and odd-indexed samples:

            $$
            \\begin{align*}
            x_n^{\\text{even}} &= x_{2n}, && n = 0,\\dots,N/2-1,\\\\
            x_n^{\\text{odd}}  &= x_{2n+1}, && n = 0,\\dots,N/2-1.
            \\end{align*}
            $$

            Rewrite the DFT sum by separating even and odd terms:

            $$
            \\begin{align*}
            X_k
            &= \\sum_{n=0}^{N/2-1} x_{2n}\\,\\omega_N^{k(2n)}
             + \\sum_{n=0}^{N/2-1} x_{2n+1}\\,\\omega_N^{k(2n+1)} \\\\
            &= \\sum_{n=0}^{N/2-1} x_{2n}\\,(\\omega_N^2)^{kn}
             + \\omega_N^k\\sum_{n=0}^{N/2-1} x_{2n+1}\\,(\\omega_N^2)^{kn}.
            \\end{align*}
            $$
            """
        ),
        MarkdownCorpusAnswer(
            name: "display-math-and-cases",
            markdown: """
            由此可得：

            $$
            \\sum_{i=1}^{n} x_i = \\frac{n(n-1)}{2}
            $$

            中文分支：

            \\[
            f(x) = \\begin{cases} 1 & x > 0 \\\\ 0 & x \\le 0 \\end{cases}
            \\]
            """
        ),
        MarkdownCorpusAnswer(
            // 2026-09-23: `\,` fused `\lambdag`, `[4pt]` painted,
            // a lone `$c$` cut off at the bottom. The
            // first two only show in the math layer, as Unicode or a size.
            name: "spacing-controls-and-short-formulas",
            markdown: """
            构造**拉格朗日函数**

            \\[
            \\mathcal{L}(\\mathbf{x},\\lambda) = f(\\mathbf{x}) + \\lambda\\,g(\\mathbf{x})
            \\]

            其中 $c$ 为常数，$x$ 与 $a$ 是变量，$\\lambda\\!g$ 同理。

            \\[
            \\begin{cases}
            \\nabla f(\\mathbf{x}) = 0,\\\\[4pt]
            g(\\mathbf{x}) = 0.
            \\end{cases}
            \\]
            """
        ),
        MarkdownCorpusAnswer(
            name: "cjk-strong-and-divider",
            markdown: """
            这是**性能强大**的语言，典型的**“未定式”**需要单独讨论。

            ---

            ### 总结

            结论是 $O(n)$ 的实现足够。
            """
        ),
        MarkdownCorpusAnswer(
            name: "table-cell-marker-opens-mid-cell",
            markdown: """
            | 名称 | 说明 |
            | --- | --- |
            | `fetch_or` | 返回**旧值**，再写回 |
            | `swap` | 直接**替换**当前值 |
            """
        ),
        MarkdownCorpusAnswer(
            name: "table-cell-text-shortens-on-close",
            markdown: """
            | 键 | 值 |
            | --- | --- |
            | *BL* | 基线 |
            | *ECX* | 扩展 |
            """
        ),
        MarkdownCorpusAnswer(
            // Blocks that start with a cluster the next chunk completes.
            // The Character-sliced layers never
            // split one; `splitGraphemeClustersSettleOnTheReopenRender` does.
            name: "emoji-completed-by-next-chunk",
            markdown: """
            ⚠️ 注意：这一段以带变体选择符的 emoji 开头。

            👍🏻 第二段以带肤色的 emoji 开头。

            1️⃣ 第一步，🇨🇳 国旗在段落中间。

            - ✔️ 列表项以 emoji 开头
            - 👨‍👩‍👧 家庭

            最后一段。
            """
        ),
        MarkdownCorpusAnswer(
            // A four-backtick fence quoting three-backtick ones, the usual
            // way to show a README template.
            name: "fence-longer-fence-quotes-shorter-ones",
            markdown: """
            模板如下：

            ````markdown
            # 项目名

            ```bash
            npm install
            ```

            说明文字。
            ````

            后文。
            """
        ),
        MarkdownCorpusAnswer(
            // A line with an info string inside a block is code, not its
            // closer.
            name: "fence-info-string-line-stays-code",
            markdown: """
            示例：

            ```text
            正文第一行
            ```python 这一行不是结束围栏
            正文第三行
            ```

            后文。
            """
        ),
        MarkdownCorpusAnswer(
            // Backticks on both sides of a word: a code span, not a fence
            // opener, so the answer is not one fallback block.
            name: "fence-code-span-at-line-start",
            markdown: """
            ```print()``` 是一个函数。

            下一段。
            """
        ),
        MarkdownCorpusAnswer(
            // SwiftMath's parser dropped every character outside ASCII:
            // `= \text{常数}.` drew as `= .` (2026-09-25).
            name: "cjk-text-inside-formulas",
            markdown: #"""
            若流动是稳态，则沿一条流线有

            $$
            \frac{p}{\rho}
            +
            \frac{|\mathbf{u}|^2}{2}
            +
            gz
            =
            \text{常数}.
            $$

            级数 $\sum 1/n^p$ 满足

            $$
            \begin{cases}
            \text{收敛,} & p > 1 \\
            \text{发散,} & p \le 1
            \end{cases}
            $$

            其中 $x_i \text{（最大值）}$ 同理。
            """#
        ),
        MarkdownCorpusAnswer(
            // `+ c+\frac…` inside `$$` was read as a list item, first as
            // `+ c` before the row had arrived; the ledger then refused every
            // revision until the answer ended (2026-09-25).
            name: "display-row-led-by-plus-and-a-letter",
            markdown: #"""
            Indeed,

            $$
            -ax^2+bx+c = -a\left(x-\frac{b}{2a}\right)^2
            + c+\frac{b^2}{4a}.
            $$

            This formula is useful.
            """#
        ),
        MarkdownCorpusAnswer(
            // Three shapes from one FFT answer that showed their source
            // (2026-10-15): `\circledast` and `\xrightarrow`, which
            // SwiftMath lacked; a padded opener around a TeX group; and a
            // list of tuples between single dollars.
            name: "circled-operators-labelled-arrows-tuple-lists",
            markdown: #"""
            ### 9.2 Convolution Theorem

            The DFT converts circular convolution into multiplication:

            $$
            x_n \circledast y_n \xrightarrow{\text{DFT}} X_k \cdot Y_k
            $$

            若向量组$ {V_1, V_2, ..., V_n}$ **线性无关**，则格拉姆矩阵**可逆**。

            2. 子问题长度 $m = 2$：对 $(0,1), (2,3), (4,5), (6,7)$ 执行蝴蝶操作，旋转因子 $W_2^0 = 1$。
            3. 子问题长度 $m = 4$：对 $(0,2), (1,3), (4,6), (5,7)$ 执行蝴蝶操作，旋转因子 $W_4^0, W_4^1$。
            """#
        ),
        MarkdownCorpusAnswer(
            // A `<br>` inside a cell cut its row in two, and the rows after it
            // became a second table headed by the next row (2026-10-15).
            name: "break-tag-inside-a-table-cell",
            markdown: #"""
            ## 性质

            | 性质 | 说明 |
            |------|------|
            | **对称性**（实数）或 **厄米特性**（复数） | \(G_{ij}=G_{ji}\)（实）<br>\(G_{ij}=\overline{G_{ji}}\)（复），即 \(G=G^\top\) 或 \(G=G^\dagger\)。 |
            | **半正定** | 对任意实向量 \(\mathbf{x}\in\mathbb{R}^n\)，有 \(\mathbf{x}^\top G \mathbf{x}= \big\|\sum_{i} x_i\mathbf{v}_i\big\|^2\ge 0\)。 |
            | **不变性** | 在正交（酉）变换下不变。 |

            ---
            """#
        ),
        MarkdownCorpusAnswer(
            // A matrix inside `$…$` on a list item's line: the undelimited
            // matrix repair wrapped the whole line in `\[…\]`, so the item's
            // words became one display formula, and the stream kept a
            // half item above it (2026-10-16).
            name: "delimited-matrix-in-a-list-item",
            markdown: #"""
            - 此外，列数大于行数时，齐次方程 $Ax=0$ 有非零解，$A$ 根本不可逆。
            - **反例：** 设 $A = \begin{pmatrix} 1 & 0 & 0 \end{pmatrix}$（$1\times 3$），$B = \begin{pmatrix} 1 \\ 0 \\ 0 \end{pmatrix}$（$3\times 1$），则 $AB = (1) = E_1$。

            ### 总结建议
            """#
        ),
        MarkdownCorpusAnswer(
            // Fenced code inside a quote, and inside a list item within it:
            // the glued-fence repair broke `> ```python` out of the quote,
            // which left its `>` lines as text and put `> ` in front of
            // every code line (2026-10-17).
            name: "fence-inside-a-quote",
            markdown: """
            > 说明：
            >
            > ```python
            > print(1)
            > ```

            > 1. 第一项
            >
            >    第一项的第二段
            >
            >    ```
            >    code here
            >    ```
            > 2. 第二项

            后文。
            """
        ),
        MarkdownCorpusAnswer(
            // A list item's code after a blank line: the blank line took the
            // opener's indentation but its code and closer kept the item's
            // three spaces (2026-10-17).
            name: "fence-in-a-list-item-after-a-blank-line",
            markdown: """
            1. 第一步：安装依赖

               这是第一步的第二段说明。

               ```bash
               npm install
                 --save-dev
               ```

            2. 第二步：运行
            """
        ),
        MarkdownCorpusAnswer(
            // 2026-12-13: an indented continuation that ends with a
            // colon was split from its item and then dropped by the
            // block-alone GFM parse, in the settled render and the reopen.
            name: "list-item-continuation-ending-in-a-colon",
            markdown: """
            在实际应用中会遇到变形。

            - **变体一（含常数系数）：**
              若已知 $a > 0$，则：
              $$\\int e^{-ax^2} dx = \\sqrt{\\frac{\\pi}{a}}$$
              *证明：* 令 $t = \\sqrt{a}x$ 即可。

            - **变体二：**
              若含有一次项 $bx$：
              $$x^2 + bx$$
            """
        ),
        MarkdownCorpusAnswer(
            // 2026-12-22: the divider's colons were dropped, so numbers in
            // a comparison table lined up on the left. Two columns have no
            // columns to align.
            name: "table-column-alignment",
            markdown: """
            各档价格如下：

            | 档位 | 单价 | 占比 | 说明 |
            | :--- | ---: | :---: | --- |
            | 基础 | 9.90 | $\\frac{1}{4}$ | 含 `a|b` 两项 |
            | 进阶 | **1,280** | 75% | 按年付费 |

            | 名称 | 数量 |
            | :---: | ---: |
            | 合计 | 1,289.90 |

            后文。
            """
        ),
    ]
}
