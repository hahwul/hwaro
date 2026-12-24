require "../spec_helper"
require "http/client"
require "json"
require "socket"

private def with_publication_site(&)
  Dir.mktmpdir do |dir|
    FileUtils.mkdir_p(File.join(dir, "content"))
    FileUtils.mkdir_p(File.join(dir, "templates"))
    File.write(File.join(dir, "config.toml"), <<-TOML)
      title = "Publication preview"
      base_url = "https://example.org"

      [feeds]
      enabled = true

      [search]
      enabled = true
      TOML
    File.write(File.join(dir, "content/index.md"), "+++\ntitle = \"Home\"\n+++\nHome.")
    File.write(File.join(dir, "content/closing.md"), <<-MD)
      +++
      title = "Closing event"
      date = 2035-05-01T00:00:00Z
      expires = 2035-06-01T00:00:00Z
      menus = ["main"]
      +++

      Last chance.
      MD
    File.write(File.join(dir, "content/opening.md"), <<-MD)
      +++
      title = "Opening event"
      date = 2035-06-01T00:00:00Z
      menus = ["main"]
      +++

      Launch day.
      MD
    File.write(File.join(dir, "templates/page.html"), <<-HTML)
      <nav>{% for item in get_menu("main") %}<a href="{{ item.url }}">{{ item.name }}</a>{% endfor %}</nav>
      <h1>{{ page.title }}</h1>{{ content }}
      HTML
    yield dir
  end
end

private def publication_build(binary : String, dir : String, flags : Array(String)) : JSON::Any
  output = IO::Memory.new
  errors = IO::Memory.new
  status = Process.run(binary, ["build", "--json"] + flags, chdir: dir, output: output, error: errors)
  raise "hwaro build exited #{status.exit_code}: #{errors}" unless status.success?
  JSON.parse(output.to_s)
end

describe "publication preview clock" do
  it "switches pages, menu, feed and search at the exact boundary in cached builds" do
    binary = hwaro_binary
    pending! "bin/hwaro not built" unless File.exists?(binary)
    with_publication_site do |dir|
      early = "2035-06-01T08:59:59.999999999+09:00"
      exact = "2035-06-01T09:00:00+09:00"
      output = File.join(dir, "public")
      surfaces = ["index.html", "rss.xml", "search.json"]
      [
        {early, "closing", "Closing event", "opening", "Opening event"},
        {exact, "opening", "Opening event", "closing", "Closing event"},
        {early, "closing", "Closing event", "opening", "Opening event"},
      ].each do |at, shown, shown_title, hidden, hidden_title|
        payload = publication_build(binary, dir, ["--at", at, "--cache"])
        payload["publication_at"].as_s.should eq(at)
        File.exists?(File.join(output, shown, "index.html")).should be_true
        File.exists?(File.join(output, hidden, "index.html")).should be_false
        surfaces.each do |path|
          result = File.read(File.join(output, path))
          result.should contain(shown_title)
          result.should_not contain(hidden_title)
        end
      end

      latest = publication_build(binary, dir, ["--at", "9999-12-31t23:59:59z", "--cache"])
      latest["publication_at"].as_s.should eq("9999-12-31T23:59:59Z")
      File.exists?(File.join(output, "opening", "index.html")).should be_true
      ["0001-01-01T00:00:00+14:00", "9999-12-31T23:59:59-14:00"].each do |at|
        publication_build(binary, dir, ["--at", at, "--cache"])["publication_at"].as_s.should eq(at)
        File.exists?(File.join(output, "index.html")).should be_true
      end
      publication_build(binary, dir, ["--cache"])["publication_at"]?.should be_nil
    end
  end

  it "compares URL plans across a scheduled publication and expiration without building" do
    binary = hwaro_binary
    pending! "bin/hwaro not built" unless File.exists?(binary)
    with_publication_site do |dir|
      args = %w[tool urls --json --at]
      before = IO::Memory.new
      status = Process.run(binary, args + ["2035-06-01T08:59:59.999999999+09:00"], chdir: dir, output: before, error: IO::Memory.new)
      status.success?.should be_true
      File.write(File.join(dir, "before.json"), before.to_s)

      changes = IO::Memory.new
      status = Process.run(binary, args + %w[2035-06-01T09:00:00+09:00 --diff before.json --fail-on-removal],
        chdir: dir, output: changes, error: IO::Memory.new)
      status.exit_code.should eq(Hwaro::Errors::EXIT_GENERIC)
      report = JSON.parse(changes.to_s)
      report["added"].as_a.map(&.["url"].as_s).should eq(["/opening/"])
      report["removed"].as_a.map(&.["url"].as_s).should eq(["/closing/"])

      invalid = IO::Memory.new
      status = Process.run(binary, args + ["2035-06-01T09:00:00"], chdir: dir, output: invalid, error: IO::Memory.new)
      status.exit_code.should eq(Hwaro::Errors::EXIT_USAGE)
      JSON.parse(invalid.to_s)["error"]["code"].as_s.should eq("HWARO_E_USAGE")
      Dir.exists?(File.join(dir, "public")).should be_false
    end
  end

  it "reports invalid or zoneless input before making changes" do
    binary = hwaro_binary
    pending! "bin/hwaro not built" unless File.exists?(binary)
    with_publication_site do |dir|
      ["2035-06-01", "2035-06-01T09:00:00", "2035-02-30T00:00:00Z", "2035-06-01T09:00:00+24:00"].each do |at|
        output = IO::Memory.new
        status = Process.run(binary, ["build", "--at", at, "--json"], chdir: dir, output: output, error: Process::Redirect::Close)
        status.exit_code.should eq(2)
        JSON.parse(output.to_s)["error"]["code"].as_s.should eq("HWARO_E_USAGE")
      end
      Dir.exists?(File.join(dir, "public")).should be_false
    end
  end

  it "keeps authored timestamp types when schema-aware new rewrites front matter in UTC" do
    binary = hwaro_binary
    pending! "bin/hwaro not built" unless File.exists?(binary)
    cases = [
      {
        %(+++\ndate = 2030-01-01\nupdated = 2030-01-02T00:00:00\nexpires = 2030-01-02T15:00:00Z\n+++\n),
        %(date = 2030-01-01\n), %(updated = 2030-01-02T00:00:00\n), %(expires = 2030-01-02T15:00:00Z\n),
      },
      {
        %(---\ndate: 2030-01-01\nupdated: 2030-01-02T00:00:00\nexpires: 2030-01-02T15:00:00Z\n---\n),
        %(date: 2030-01-01\n), %(updated: 2030-01-02T00:00:00\n), %(expires: 2030-01-02T15:00:00Z\n),
      },
    ]
    cases.each do |archetype, date, updated, expires|
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "config.toml"), <<-TOML)
          [[content.schema]]
          sections = ["posts"]
          [content.schema.fields.editor]
          type = "string"
          required = true
          TOML
        Dir.mkdir(File.join(dir, "archetypes"))
        File.write(File.join(dir, "archetypes/posts.md"), archetype)
        status = Process.run(binary, %w[new posts/entry --field editor=Mina],
          env: {"TZ" => "UTC"}, chdir: dir, output: Process::Redirect::Close)
        status.success?.should be_true
        source = File.read(File.join(dir, "content/posts/entry.md"))
        source.should contain(date)
        source.should contain(updated)
        source.should contain(expires)
      end
    end
  end

  it "serves the requested instant and retains it after a content edit" do
    binary = hwaro_binary
    pending! "bin/hwaro not built" unless File.exists?(binary)
    with_publication_site do |dir|
      listener = TCPServer.new("127.0.0.1", 0)
      port = listener.local_address.port
      listener.close
      at = "2035-06-01T09:00:00+09:00"
      process = Process.new(
        binary, args: ["serve", "--at", at, "--json", "--port", port.to_s, "--no-live-reload"],
        chdir: dir, output: Process::Redirect::Pipe, error: Process::Redirect::Close,
      )
      begin
        line = Channel(String?).new(1)
        spawn { line.send(process.output.gets) }
        first_line = select
        when value = line.receive then value || raise "hwaro serve exited without signaling readiness"
        when timeout(20.seconds) then raise "hwaro serve did not signal readiness"
        end
        ready = JSON.parse(first_line)
        ready["event"].as_s.should eq("ready")
        ready["publication_at"].as_s.should eq(at)

        HTTP::Client.new("127.0.0.1", port) do |client|
          client.connect_timeout = 2.seconds
          client.read_timeout = 2.seconds
          client.get("/opening/").body.should contain("Launch day.")
          client.get("/closing/").status_code.should eq(404)

          path = File.join(dir, "content/opening.md")
          File.write(path, File.read(path).sub("Launch day.", "Edited preview."))
          deadline = Time.instant + 10.seconds
          loop do
            response = client.get("/opening/")
            break if response.status_code == 200 && response.body.includes?("Edited preview.")
            raise "Edited future-dated content did not reach the preview" if Time.instant > deadline
            sleep 100.milliseconds
          end
        end
      ensure
        process.terminate(graceful: true) rescue nil
        process.wait
      end
    end
  end
end
