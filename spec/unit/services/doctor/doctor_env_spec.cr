require "../../../spec_helper"
require "../../../../src/services/doctor"

# doctor validates the same config as `hwaro build --env X`: the
# config.<env>.toml overlay is merged before the checks run.
private def env_site(dir : String) : Nil
  File.write(File.join(dir, "config.toml"), %(title = "S"\nbase_url = "https://example.com"\n))
  File.write(File.join(dir, "config.prod.toml"), %([csp]\nenabled = true\nmode = "bogus"\n))
  FileUtils.mkdir_p(File.join(dir, "content"))
end

private def env_doctor(dir : String, env : String?) : Hwaro::Services::Doctor
  Hwaro::Services::Doctor.new(
    content_dir: File.join(dir, "content"),
    config_path: File.join(dir, "config.toml"),
    templates_dir: File.join(dir, "templates"),
    env: env,
  )
end

describe "Doctor with an environment overlay" do
  it "checks generated pages from the selected environment against its schema" do
    Dir.mktmpdir do |dir|
      env_site(dir)
      Dir.cd(dir) do
        Dir.mkdir("data")
        File.write("data/items.json", %([{"id":"blue","name":"Blue"}]))
        File.write("config.prod.toml", <<-TOML)
          [[content.generate]]
          source = "items"
          section = "products"
          slug = "id"
          title = "name"
          [[content.schema]]
          sections = ["products"]
          [content.schema.fields.author]
          type = "string"
          required = true
          TOML
        issues = env_doctor(dir, "prod").run.select(&.id.==("content-schema-violation"))
        issues.map(&.file).should eq([File.join(dir, "content/products/blue.md")])
      end
    end
  end

  it "uses overlay languages when applying draft cascades during schema checks" do
    Dir.mktmpdir do |dir|
      env_site(dir)
      File.write(File.join(dir, "config.prod.toml"), <<-TOML)
        [languages.en]
        [languages.ko]
        [[content.schema]]
        sections = ["posts"]
        [content.schema.fields.author]
        type = "string"
        required = true
        TOML
      Dir.mkdir(File.join(dir, "content/posts"))
      File.write(File.join(dir, "content/posts/_index.ko.md"), "+++\n[cascade]\ndraft = true\n+++\n")
      File.write(File.join(dir, "content/posts/a.ko.md"), "+++\ntitle = \"Draft\"\n+++\n")
      issues = env_doctor(dir, "prod").run.select(&.id.==("content-schema-violation"))
      issues.should be_empty
    end
  end

  it "reports an error that only the overlay introduces" do
    Dir.mktmpdir do |dir|
      env_site(dir)
      issues = env_doctor(dir, "prod").run
      issues.any? { |i| i.id == "config-parse-error" && i.message.includes?("csp") }.should be_true
    end
  end

  it "ignores the overlay when no environment is given" do
    Dir.mktmpdir do |dir|
      env_site(dir)
      env_doctor(dir, nil).run.any? { |i| i.id == "config-parse-error" }.should be_false
    end
  end

  it "exposes --env on the doctor command" do
    Hwaro::CLI::Commands::Tool::DoctorCommand.metadata.flags.any? { |f| f.long == "--env" }.should be_true
  end
end
