# CommonMark comparison for Markdown revision 13

The [official examples](NATIVE_MARKDOWN.md#compatibility) are the conformance
test. A separate comparison against commonmark.js 0.31.2 found 3,375 HTML
differences on [the previous main branch](https://github.com/hahwul/hwaro/commit/8233b92d529dd818f9cc7ca5254b11c27c8048e0).
These represent 3,360 distinct Markdown inputs. For example, cmark 0.31.2
agreed with the previous Hwaro output on 2,589 of the 3,375 cases. The
[specification](https://spec.commonmark.org/0.31.2/) guides the decisions below.

The comparison used all triples of 47 block lines, plus two seeded samples
of 100,000 documents each covering blocks and inlines. Each sample started
with seed 135. Raw HTML was enabled. The three sets went from 868, 1,946
and 561 differences to 266, 584 and 336. No previously matching input
changed in the 303,823 comparisons.

Each row counts a case once by its main difference. Of the 2,257 changed
outputs, 2,189 now match commonmark.js byte for byte. In 68 cases a second
difference remains. The other 1,118 outputs stayed the same.

| Input or difference | Before | Now match | Still differ | Hwaro behavior |
| --- | ---: | ---: | ---: | --- |
| First visible line after definitions | 1,660 | 1,660 | 0 | Trim paragraph and setext heading edges (§§4.3, 4.8). |
| Indented next definition on a lazy line | 353 | 291 | 62 | Recognize up to three leading spaces. Four spaces exceed the limit (§4.7). |
| Definition followed by a thematic break | 746 | 0 | 746 | Emit the rule without an empty paragraph (§§4.1, 4.7). |
| Whitespace on blank lines in fenced code | 31 | 0 | 31 | Preserve data beyond list and fence indentation (§§4.5, 5.2). One case also had paragraph padding, now removed. |
| Blank after an outdented definition | 6 | 0 | 6 | End the item before the next block (§5.2). |
| Thematic break plus a second discrepancy | 5 | 0 | 5 | Fix the other paragraph or definition and keep the rule alone. |
| New empty quote or item after a definition | 13 | 13 | 0 | Keep the new container open for its own content (§§5.1, 5.2). |
| Space from `&#32;` before a break | 195 | 0 | 195 | Keep the decoded character as text (§2.5). |
| Tabs before internal line endings | 193 | 193 | 0 | Consume only the final run of ASCII spaces (§§2.2, 6.7, 6.8). |
| Inline HTML in image descriptions | 65 | 0 | 65 | Escape angle brackets in the HTML attribute. Both spellings yield the same alt text (§6.4). |
| Whitespace inside angle destinations | 32 | 32 | 0 | Encode spaces and tabs at either edge of the URI (§6.3). |
| Tabs separating link components | 75 | 0 | 75 | Accept tabs around destinations and titles (§§4.7, 6.3). |
| Character reference in fence info | 1 | 0 | 1 | Use the first word after decoding. Language class rendering is optional (§4.5). |
| **Total** | **3,375** | **2,189** | **1,186** | |

## Boundaries worth testing

* With `> [id]: /u` followed by `  Read [id]`, Hwaro keeps the paragraph
  in the quote as both reference implementations do. It removes the two
  spaces when the first visible line becomes the paragraph start. The
  [block parsing strategy](https://spec.commonmark.org/0.31.2/#phase-1-block-structure)
  resolves definitions at paragraph close. Trimming every line earlier
  would also change wrapped code spans and link titles.
* With `- [r]: /u`, then `[s]: /v`, then `>` and `> a`, there is one
  block quote. The empty first line belongs to the newly opened quote.
  A physical blank after the outdented definition still ends the list.
* In `[x]( < a > )` only the two inner spaces belong to the destination.
  The renderer and the link walker both see `%20a%20`.
* Inside a paragraph, a tab followed by two spaces and a newline produces
  a tab and a hard break. Reversing the spaces and tab gives a soft break
  and preserves all three characters. Paragraph edges still lose spaces
  and tabs under [§4.8](https://spec.commonmark.org/0.31.2/#paragraphs).
