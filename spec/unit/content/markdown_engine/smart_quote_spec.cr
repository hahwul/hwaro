require "../../../spec_helper"

private def smart_html(text : String) : String
  Hwaro::Content::MarkdownEngine.to_html(text, Hwaro::Content::MarkdownEngine::Options.new(smart: true))
end

describe "Markdown smart punctuation" do
  it "handles quotes around formatting, apostrophes and literal code" do
    smart_html(%("It's *here*" -- 'yes' --- ... `"no"`)).should eq(
      %(<p>“It’s <em>here</em>” – ‘yes’ — … <code>&quot;no&quot;</code></p>\n))
  end

  it "keeps punctuation local to its context in mixed text" do
    examples = {
      %("é")        => "“é”",
      "'hello'"     => "‘hello’",
      "she's"       => "she’s",
      %("**bold**") => "“<strong>bold</strong>”",
      "`'hi'`"      => "<code>'hi'</code>",
      "[\"a\"](b)"  => %(<a href="b">“a”</a>),
      "..."         => "…",
      "--"          => "–",
      "---"         => "—",
    }
    rng = Random.new(1114)
    words = examples.keys
    20_000.times do
      input = Array.new(rng.rand(1..8)) { words.sample(rng) }
      expected = input.join(' ') { |word| examples[word] }
      smart_html("Text " + input.join(' ')).should eq("<p>Text #{expected}</p>\n")
    end
  end

  it "preserves single punctuation and trailing spaces around transformed runs" do
    smart_html("a.b-c .... ..... ------ ------- -------- ---------  \n끝...").should eq(
      "<p>a.b-c …. ….. —— —–– –––– ———<br />\n끝…</p>\n")
  end

  it "avoids repeated walks over matched quote delimiters" do
    text = "\"'" * 40_000
    Time.measure { smart_html(text) }.should be < 500.milliseconds
  end
end
