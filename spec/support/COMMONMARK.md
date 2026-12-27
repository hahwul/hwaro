# CommonMark examples

[CommonMark Spec 0.31.2](https://github.com/commonmark/commonmark-spec/blob/0.31.2/spec.txt)
by John MacFarlane, published January 28, 2024. The examples in
`commonmark_examples.cr` are distributed under the same
[CC BY-SA 4.0 license](https://creativecommons.org/licenses/by-sa/4.0/).

The inline data contains only the 652 examples, in source order. Each line is
a JSON pair of Markdown input and expected HTML. The example fences and
separator have been removed and the spec's `→` placeholders converted
to tabs. No HTML normalization is applied. From the repository root,
`crystal run scripts/compare_markdown.cr -- /path/to/spec.txt` verifies
the source checksum, the extracted pairs and all three line endings.
