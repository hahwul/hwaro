require "../support/build_helper"

# =============================================================================
# Pagination functional tests
#
# Verifies paginator variables, navigation links, per-section pagination
# overrides, and edge cases.
# =============================================================================

PAGINATION_CONFIG = <<-TOML
  title = "Test"
  base_url = "http://localhost"

  [pagination]
  enabled = true
  per_page = 2
  TOML

describe "Pagination: Paginator variables" do
  it "exposes paginator.current_index on each page" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
        "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
        "blog/p3.md"     => "---\ntitle: P3\n---\nP3",
        "blog/p4.md"     => "---\ntitle: P4\n---\nP4",
        "blog/p5.md"     => "---\ntitle: P5\n---\nP5",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "PAGE={{ paginator.current_index }}|{{ section_list }}{{ pagination }}",
      },
    ) do
      page1 = File.read("public/blog/index.html")
      page1.should contain("PAGE=1")

      page2 = File.read("public/blog/page/2/index.html")
      page2.should contain("PAGE=2")

      page3 = File.read("public/blog/page/3/index.html")
      page3.should contain("PAGE=3")
    end
  end
end

describe "Pagination: file and directory conflicts" do
  it "finds the same conflict in cached and clean builds and recovers as page counts change" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "Blog",
        "blog/a.md"      => "First",
        "blog/b.md"      => "Second",
        "blog/c.md"      => "Third",
      },
      template_files: {"page.html" => "{{ content }}", "section.html" => "PAGE={{ paginator.current_index }}|{{ section_list }}{{ pagination }}"},
      cache: true,
    ) do |_, builder|
      pager_path = "blog/page/2/index.html"
      before = File.read("public/#{pager_path}")
      File.write("content/notes.md", "+++\npath = \"#{pager_path}/notes\"\n+++\nNotes")

      warm = Hwaro::Config::Options::BuildOptions.new(cache: true, parallel: true)
      cold = Hwaro::Config::Options::BuildOptions.new(output_dir: "clean", parallel: false)
      message = /Pagination page 2 of 'blog\/_index.md' conflicts with page 'notes.md'/
      warm_error = expect_raises(Hwaro::HwaroError, message) { builder.run(warm) }
      clean_builder = Hwaro::Core::Build::Builder.new
      Hwaro::Content::Hooks.all.each { |hook| clean_builder.register(hook) }
      clean_error = expect_raises(Hwaro::HwaroError, message) { clean_builder.run(cold) }
      warm_error.code.should eq(Hwaro::Errors::HWARO_E_IO)
      warm_error.message.should eq(clean_error.message)
      File.read("public/#{pager_path}").should eq(before)

      File.delete("content/blog/c.md")
      builder.run(warm).should be_true
      File.read("public/#{pager_path}/notes/index.html").should contain("Notes")

      File.delete("content/notes.md")
      File.write("content/blog/c.md", "Third")
      builder.run(warm).should be_true
      clean_builder.run(cold).should be_true
      trees = %w[public clean].map do |root|
        Dir.glob("#{root}/**/*").select { |path| File.file?(path) }
          .to_h { |path| {Hwaro::Utils::PathUtils.relative_path(path, root), File.read(path)} }
      end
      trees[0].should eq(trees[1])
      File.read("public/#{pager_path}").should eq(before)
    end
  end

  it "rejects a custom paginate_path blocked by the section's own HTML file" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "+++\npaginate = 1\n+++\nBlog",
        "blog/a.md"      => "First",
        "blog/b.md"      => "Second",
      },
      template_files: {"page.html" => "{{ content }}", "section.html" => "{{ section_list }}"},
    ) do |_, builder|
      File.write("content/blog/_index.md", "+++\npaginate = 1\npaginate_path = \"index.html\"\n+++\nBlog")
      message = /Pagination page 2 of 'blog\/_index.md' conflicts with page 'blog\/_index.md'/
      expect_raises(Hwaro::HwaroError, message) { builder.run(Hwaro::Config::Options::BuildOptions.new) }
      expect_raises(Hwaro::HwaroError, message) { Hwaro::Core::Build::Builder.new.plan_urls(Hwaro::Config::Options::BuildOptions.new) }
    end
  end
end

describe "Pagination: Navigation links" do
  it "generates pagination HTML with prev/next links" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
        "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
        "blog/p3.md"     => "---\ntitle: P3\n---\nP3",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "PAGE={{ paginator.current_index }}|{{ section_list }}{{ pagination }}",
      },
    ) do
      # First page: prev is disabled, has next link
      page1 = File.read("public/blog/index.html")
      page1.should contain("PAGE=1")
      page1.should contain("pagination-prev pagination-disabled")
      page1.should contain("rel=\"next\"")

      # Last page: has prev link, next is disabled
      page2 = File.read("public/blog/page/2/index.html")
      page2.should contain("PAGE=2")
      page2.should contain("pagination-next pagination-disabled")
    end
  end
end

describe "Pagination: Page content distribution" do
  it "distributes correct number of items per page" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\nsort_by: title\n---\n",
        "blog/a.md"      => "---\ntitle: AAA\n---\nA",
        "blog/b.md"      => "---\ntitle: BBB\n---\nB",
        "blog/c.md"      => "---\ntitle: CCC\n---\nC",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "COUNT={{ paginator.pages | length }}|{{ section_list }}{{ pagination }}",
      },
    ) do
      # First page: 2 items
      page1 = File.read("public/blog/index.html")
      page1.should contain("COUNT=2")

      # Second page: 1 item
      page2 = File.read("public/blog/page/2/index.html")
      page2.should contain("COUNT=1")
    end
  end
end

describe "Pagination: Single page (no pagination needed)" do
  it "does not create extra pages when all items fit on one page" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "TOTAL={{ paginator.total_pages }}|{{ section_list }}{{ pagination }}",
      },
    ) do
      page1 = File.read("public/blog/index.html")
      page1.should contain("TOTAL=1")
      File.exists?("public/blog/page/2/index.html").should be_false
    end
  end
end

describe "Pagination: Prev/Next URLs in pagination HTML" do
  it "includes correct page links in pagination navigation" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
        "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
        "blog/p3.md"     => "---\ntitle: P3\n---\nP3",
        "blog/p4.md"     => "---\ntitle: P4\n---\nP4",
        "blog/p5.md"     => "---\ntitle: P5\n---\nP5",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "{{ section_list }}{{ pagination }}",
      },
    ) do
      # Page 1 links to page 2
      page1 = File.read("public/blog/index.html")
      page1.should contain("href=\"http://localhost/blog/page/2/\"")

      # Page 2 links to page 3
      page2 = File.read("public/blog/page/2/index.html")
      page2.should contain("href=\"http://localhost/blog/page/3/\"")

      # All three pages should exist
      File.exists?("public/blog/index.html").should be_true
      File.exists?("public/blog/page/2/index.html").should be_true
      File.exists?("public/blog/page/3/index.html").should be_true
    end
  end
end

describe "Pagination: Large per_page value" do
  it "does not create extra pages when per_page exceeds items" do
    config = <<-TOML
      title = "Test"
      base_url = "http://localhost"

      [pagination]
      enabled = true
      per_page = 100
      TOML

    build_site(
      config,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
        "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "{{ section_list }}{{ pagination }}",
      },
    ) do
      html = File.read("public/blog/index.html")
      html.should contain("P1")
      html.should contain("P2")
      # No pagination-next link since all items fit on one page
      File.exists?("public/blog/page/2/index.html").should be_false
    end
  end
end

describe "Pagination: pagination_obj exposes individual variables" do
  it "exposes current_page, total_pages, has_previous, has_next on each page" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
        "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
        "blog/p3.md"     => "---\ntitle: P3\n---\nP3",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "CP={{ pagination_obj.current_page }}|TP={{ pagination_obj.total_pages }}|HP={{ pagination_obj.has_previous }}|HN={{ pagination_obj.has_next }}",
      },
    ) do
      page1 = File.read("public/blog/index.html")
      page1.should contain("CP=1")
      page1.should contain("TP=2")
      page1.should contain("HP=false")
      page1.should contain("HN=true")

      page2 = File.read("public/blog/page/2/index.html")
      page2.should contain("CP=2")
      page2.should contain("TP=2")
      page2.should contain("HP=true")
      page2.should contain("HN=false")
    end
  end

  it "exposes previous_url and next_url" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
        "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
        "blog/p3.md"     => "---\ntitle: P3\n---\nP3",
        "blog/p4.md"     => "---\ntitle: P4\n---\nP4",
        "blog/p5.md"     => "---\ntitle: P5\n---\nP5",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "PREV={{ pagination_obj.previous_url }}|NEXT={{ pagination_obj.next_url }}",
      },
    ) do
      # Page 1: no previous, next is page 2
      page1 = File.read("public/blog/index.html")
      page1.should contain("PREV=|NEXT=/blog/page/2/")

      # Page 2: previous is page 1, next is page 3
      page2 = File.read("public/blog/page/2/index.html")
      page2.should contain("PREV=/blog/|NEXT=/blog/page/3/")

      # Page 3: previous is page 2, no next
      page3 = File.read("public/blog/page/3/index.html")
      page3.should contain("PREV=/blog/page/2/|NEXT=")
    end
  end

  it "exposes per_page and total_items" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
        "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
        "blog/p3.md"     => "---\ntitle: P3\n---\nP3",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "PP={{ pagination_obj.per_page }}|TI={{ pagination_obj.total_items }}",
      },
    ) do
      page1 = File.read("public/blog/index.html")
      page1.should contain("PP=2")
      page1.should contain("TI=3")
    end
  end

  it "renders empty when pagination is disabled" do
    config = <<-TOML
      title = "Test"
      base_url = "http://localhost"

      [pagination]
      enabled = false
      per_page = 1
      TOML

    build_site(
      config,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
        "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "CP={{ pagination_obj.current_page }}|TP={{ pagination_obj.total_pages }}",
      },
    ) do
      # pagination_obj still available with single-page defaults when disabled
      html = File.read("public/blog/index.html")
      html.should contain("CP=1|TP=1")
    end
  end

  it "exposes pagination_obj.html with pre-rendered HTML" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
        "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
        "blog/p3.md"     => "---\ntitle: P3\n---\nP3",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "{{ pagination_obj.html }}",
      },
    ) do
      page1 = File.read("public/blog/index.html")
      page1.should contain("pagination")
      page1.should contain("pagination-prev")
    end
  end
end

describe "Pagination: Disabled pagination" do
  it "does not paginate when pagination is disabled" do
    config = <<-TOML
      title = "Test"
      base_url = "http://localhost"

      [pagination]
      enabled = false
      per_page = 1
      TOML

    build_site(
      config,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
        "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
        "blog/p3.md"     => "---\ntitle: P3\n---\nP3",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "{{ section_list }}",
      },
    ) do
      # All items on one page
      html = File.read("public/blog/index.html")
      html.should contain("P1")
      html.should contain("P2")
      html.should contain("P3")
      File.exists?("public/blog/page/2/index.html").should be_false
    end
  end
end

describe "Pagination: unusable paginate_path" do
  # `paginate_path` is both the output path component and the URL the pager
  # links advertise. A traversing value made the output-dir guard refuse every
  # pager write in silence while the section index still linked to
  # /blog/../../2/ — the only navigation to pages that were never written.
  it "falls back to \"page\" and warns for a traversing paginate_path" do
    log = with_captured_log do
      build_site(
        PAGINATION_CONFIG,
        content_files: {
          "blog/_index.md" => "---\ntitle: Blog\npaginate_path: \"../..\"\n---\n",
          "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
          "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
          "blog/p3.md"     => "---\ntitle: P3\n---\nP3",
        },
        template_files: {
          "page.html"    => "{{ content }}",
          "section.html" => "next=[{{ paginator.next }}]|last=[{{ paginator.last }}]",
        },
      ) do
        # Every advertised pager page exists on disk.
        page1 = File.read("public/blog/index.html")
        page1.should contain("next=[/blog/page/2/]")
        page1.should contain("last=[/blog/page/2/]")
        File.exists?("public/blog/page/2/index.html").should be_true
      end
    end

    log.should contain("paginate_path")
    log.should contain("_index.md")
  end

  it "falls back to \"page\" for an empty paginate_path instead of emitting //" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\npaginate_path: \"\"\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
        "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
        "blog/p3.md"     => "---\ntitle: P3\n---\nP3",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "next=[{{ paginator.next }}]",
      },
    ) do
      page1 = File.read("public/blog/index.html")
      page1.should_not contain("/blog//2/")
      page1.should contain("next=[/blog/page/2/]")
      File.exists?("public/blog/page/2/index.html").should be_true
    end
  end

  it "keeps a custom paginate_path working" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "blog/_index.md" => "---\ntitle: Blog\npaginate_path: \"sida\"\n---\n",
        "blog/p1.md"     => "---\ntitle: P1\n---\nP1",
        "blog/p2.md"     => "---\ntitle: P2\n---\nP2",
        "blog/p3.md"     => "---\ntitle: P3\n---\nP3",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "next=[{{ paginator.next }}]",
      },
    ) do
      File.read("public/blog/index.html").should contain("next=[/blog/sida/2/]")
      File.exists?("public/blog/sida/2/index.html").should be_true
    end
  end
end

# Regression: the root `_index.md` is a section named "" and the per-page
# template variables gated the section listing on a non-empty name, so the
# homepage's `section.pages` / `paginator.pages` / `section.pages_count` were
# always empty while `section.list` and `get_section` listed its pages.
describe "Pagination: root section listing" do
  it "exposes the homepage's pages through section.pages and paginator.pages" do
    build_site(
      PAGINATION_CONFIG,
      content_files: {
        "_index.md" => "---\ntitle: Home\n---\n",
        "r1.md"     => "---\ntitle: R1\ndate: 2024-01-01\n---\nR1",
        "r2.md"     => "---\ntitle: R2\ndate: 2024-01-02\n---\nR2",
        "r3.md"     => "---\ntitle: R3\ndate: 2024-01-03\n---\nR3",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "S={% for p in section.pages %}[{{ p.title }}]{% endfor %}|P={% for p in paginator.pages %}[{{ p.title }}]{% endfor %}|N={{ section.pages_count }}",
      },
    ) do
      File.read("public/index.html").should eq("S=[R3][R2]|P=[R3][R2]|N=2")
      File.read("public/page/2/index.html").should eq("S=[R1]|P=[R1]|N=1")
    end
  end

  it "lists the homepage's pages when pagination is off" do
    build_site(
      "title = \"Test\"\nbase_url = \"http://localhost\"\n",
      content_files: {
        "_index.md" => "---\ntitle: Home\n---\n",
        "r1.md"     => "---\ntitle: R1\ndate: 2024-01-01\n---\nR1",
        "r2.md"     => "---\ntitle: R2\ndate: 2024-01-02\n---\nR2",
      },
      template_files: {
        "page.html"    => "{{ content }}",
        "section.html" => "S={% for p in section.pages %}[{{ p.title }}]{% endfor %}",
      },
    ) do
      File.read("public/index.html").should eq("S=[R2][R1]")
    end
  end
end
