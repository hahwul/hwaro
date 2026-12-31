require "../../spec_helper"
require "../../../src/utils/file_safe"
require "../../../src/utils/digest_utils"

describe Hwaro::Utils::FileSafe do
  describe ".read_source" do
    it "reads past a stale size hint and clears the previous source before a shorter read" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "page.md")
        buffer = IO::Memory.new
        File.write(path, "x" * 500)
        hint = File.info(path)
        ["한글" * 30_000, "short", "", "a\0b"].each do |text|
          File.write(path, text)
          Hwaro::Utils::FileSafe.read_source(path, hint, buffer).to_slice.should eq(text.to_slice)
        end
      end
    end

    it "reads to EOF despite stale sizes, including empty and multi-buffer sources" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "page.md")
        File.write(path, "")
        small = File.info(path)
        text = "updated 한글\n" * 100_000
        File.write(path, text)
        Hwaro::Utils::FileSafe.read_source(path, small).should eq(text)
        large = File.info(path)
        File.write(path, "")
        Hwaro::Utils::FileSafe.read_source(path, large).should eq("")
        File.delete(path)
        expect_raises(File::NotFoundError) { Hwaro::Utils::FileSafe.read_source(path, large) }
      end
    end
  end

  describe ".digest_file" do
    it "streams binary, empty and multi-buffer files without carrying over an earlier input" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "watched.bin")
        checksum = Hwaro::Utils::DigestUtils::Reusable(Digest::MD5).new
        # An interrupted read can have already fed bytes to the context.
        checksum.start.update("partial")
        ["", "한글\0" * 10_000, "a" * 32_768, "short", ""].each do |body|
          File.write(path, body)
          Hwaro::Utils::FileSafe.digest_file(path, checksum.start).should eq(Digest::MD5.hexdigest(body))
        end
        File.delete(path)
        expect_raises(File::NotFoundError) { Hwaro::Utils::FileSafe.digest_file(path, checksum.start) }
      end
    end
  end

  describe ".mkdir_p" do
    it "handles missing parents and existing leaves in fresh trees" do
      Dir.mktmpdir do |root|
        target = File.join(root, "section", "post")
        2.times { Hwaro::Utils::FileSafe.mkdir_p(target, fresh: true) }
        Dir.exists?(target).should be_true
        sibling = File.join(root, "section", "other")
        Hwaro::Utils::FileSafe.mkdir_p(sibling, fresh: true)
        Dir.exists?(sibling).should be_true
      end
    end

    it "creates a nested directory" do
      Dir.mktmpdir do |root|
        target = File.join(root, "a", "b", "c")
        Hwaro::Utils::FileSafe.mkdir_p(target)
        Dir.exists?(target).should be_true
      end
    end

    it "is a no-op when the directory already exists" do
      Dir.mktmpdir do |root|
        target = File.join(root, "exists")
        Dir.mkdir_p(target)
        Hwaro::Utils::FileSafe.mkdir_p(target)
        Dir.exists?(target).should be_true
      end
    end

    # The parent walk stops at the deepest ancestor that already exists
    # instead of visiting every component from the root, so these pin the
    # shapes where "where do I start creating?" is decided.
    it "creates only the missing tail below an existing ancestor" do
      Dir.mktmpdir do |root|
        Dir.mkdir_p(File.join(root, "a", "b"))
        target = File.join(root, "a", "b", "c", "d")
        Hwaro::Utils::FileSafe.mkdir_p(target)
        Dir.exists?(target).should be_true
        Dir.exists?(File.join(root, "a", "b", "c")).should be_true
      end
    end

    it "tolerates a trailing separator" do
      Dir.mktmpdir do |root|
        target = File.join(root, "a", "b")
        Hwaro::Utils::FileSafe.mkdir_p(target + File::SEPARATOR)
        Dir.exists?(target).should be_true
      end
    end

    it "creates a relative nested path" do
      Dir.mktmpdir do |root|
        Dir.cd(root) do
          Hwaro::Utils::FileSafe.mkdir_p(Path["public", "posts", "hello"])
          Dir.exists?(File.join(root, "public", "posts", "hello")).should be_true
        end
      end
    end

    it "resolves .. segments the same way the caller wrote them" do
      Dir.mktmpdir do |root|
        target = File.join(root, "a", "..", "b", "c")
        Hwaro::Utils::FileSafe.mkdir_p(target)
        Dir.exists?(File.join(root, "b", "c")).should be_true
      end
    end

    # Regression: an output_dir that is a dangling symlink (`public ->
    # nowhere`) made `Dir.exists?` false — it resolves the link — while
    # `Dir.mkdir` still hit EEXIST on the link itself, so the wrapper re-raised
    # a bare `File::AlreadyExistsError` ("File exists") that never mentioned
    # the symlink.
    it "raises a classified error for a dangling symlink instead of raw EEXIST" do
      Dir.mktmpdir do |root|
        link = File.join(root, "public")
        target = File.join(root, "nowhere")
        File.symlink(target, link)

        err = expect_raises(Hwaro::HwaroError) do
          Hwaro::Utils::FileSafe.mkdir_p(link)
        end
        err.code.should eq(Hwaro::Errors::HWARO_E_IO)
        err.message.to_s.should contain("public")
        err.message.to_s.should contain("nowhere")
        # Never create (or otherwise touch) whatever the link points at.
        Dir.exists?(target).should be_false
        File.exists?(target).should be_false
      end
    end

    # Same failure one level up: the leaf is fine, but a parent component of
    # the path is the dangling link, which is what a build hits on the first
    # `public/<section>/` it creates.
    it "names the dangling symlink when it is a parent component" do
      Dir.mktmpdir do |root|
        link = File.join(root, "public")
        File.symlink(File.join(root, "nowhere"), link)

        err = expect_raises(Hwaro::HwaroError) do
          Hwaro::Utils::FileSafe.mkdir_p(File.join(link, "blog"))
        end
        err.code.should eq(Hwaro::Errors::HWARO_E_IO)
        err.message.to_s.should contain("public")
      end
    end

    # A symlink that DOES resolve to a directory is a legitimate output_dir
    # (`public -> /var/www/site`) and must keep working untouched.
    it "succeeds when the path is a symlink to an existing directory" do
      Dir.mktmpdir do |root|
        real = File.join(root, "real")
        Dir.mkdir_p(real)
        link = File.join(root, "public")
        File.symlink(real, link)

        Hwaro::Utils::FileSafe.mkdir_p(File.join(link, "blog"))
        Dir.exists?(File.join(real, "blog")).should be_true
      end
    end

    it "raises when the path exists as a file" do
      Dir.mktmpdir do |root|
        path = File.join(root, "file")
        File.write(path, "hi")
        expect_raises(File::AlreadyExistsError) do
          Hwaro::Utils::FileSafe.mkdir_p(path)
        end
      end
    end

    # Drives many fibers at the same shared parent so the per-component race
    # window is exercised. Pre-fix, EEXIST on a shared parent surfaced as
    # "Unable to create directory: '…': File exists" because the wrapper's
    # whole-call retry could re-race and the leaf-only fallback check was
    # false.
    #
    # Note: meaningful only under `-Dpreview_mt`. In ST mode the syscalls
    # serialize and the race window never opens, so this test still asserts
    # the post-conditions but cannot catch an MT regression.
    it "tolerates concurrent creation of siblings under a shared parent" do
      Dir.mktmpdir do |root|
        # Multiple shared parents (deep tree) amplify the cascading race
        # that the single-retry implementation could not absorb.
        base = File.join(root, "ko", "development")

        worker_count = 32
        done = Channel(Exception?).new(worker_count)

        worker_count.times do |i|
          spawn do
            Hwaro::Utils::FileSafe.mkdir_p(File.join(base, "page_#{i}"))
            done.send(nil)
          rescue ex
            done.send(ex)
          end
        end

        errors = [] of Exception
        worker_count.times do
          if err = done.receive
            errors << err
          end
        end

        errors.should be_empty
        worker_count.times do |i|
          Dir.exists?(File.join(base, "page_#{i}")).should be_true
        end
      end
    end
  end

  describe ".atomic_write" do
    it "cleans up an abandoned stream on early exit" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "index.json")
        Hwaro::Utils::FileSafe.atomic_write(path) do |file|
          file << "partial"
          break
        end
        Dir.children(dir).should be_empty
      end
    end

    it "discards a partial stream on failure" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "index.json")
        File.write(path, "old")
        expect_raises(IO::Error, "failed") do
          Hwaro::Utils::FileSafe.atomic_write(path) do |file|
            file << "partial"
            file.flush
            File.read(path).should eq("old")
            raise IO::Error.new("failed")
          end
        end
        File.read(path).should eq("old")
        Dir.children(dir).should eq(["index.json"])
      end
    end

    it "writes content to a new file" do
      Dir.mktmpdir do |root|
        path = File.join(root, "index.html")
        Hwaro::Utils::FileSafe.atomic_write(path, "<p>hello</p>")
        File.read(path).should eq("<p>hello</p>")
      end
    end

    it "replaces an existing file's content" do
      Dir.mktmpdir do |root|
        path = File.join(root, "index.html")
        File.write(path, "old bytes")
        Hwaro::Utils::FileSafe.atomic_write(path, "new bytes")
        File.read(path).should eq("new bytes")
      end
    end

    it "keeps an open reader on the previous bytes while publishing a byte slice" do
      posix_only!("rename with an open reader")
      Dir.mktmpdir do |dir|
        path = File.join(dir, "index.html")
        File.write(path, "first")
        File.open(path) do |reader|
          bytes = Bytes[1, 0, 255, 2]
          Hwaro::Utils::FileSafe.atomic_write(path, bytes[1, 2])
          reader.gets_to_end.should eq("first")
          File.read(path).to_slice.should eq(Bytes[0, 255])
        end
        Dir.children(dir).should eq(["index.html"])
      end
    end

    it "leaves no temp-file siblings behind" do
      Dir.mktmpdir do |root|
        path = File.join(root, "index.html")
        Hwaro::Utils::FileSafe.atomic_write(path, "content")
        Dir.glob(File.join(root, "*.tmp")).should be_empty
        Dir.children(root).should eq(["index.html"])
      end
    end

    # Regression: the temp name was `<target>.<pid>.<fiber>.tmp`, ~22 bytes
    # longer than the target, so a file whose own name fit NAME_MAX (255) but
    # was over ~233 bytes failed with "File name too long".
    it "writes a file whose name is close to NAME_MAX" do
      posix_only!("Windows caps the whole path at 260 characters")
      Dir.mktmpdir do |root|
        path = File.join(root, "#{"b" * 250}.svg")
        Hwaro::Utils::FileSafe.atomic_write(path, "<svg/>")
        File.read(path).should eq("<svg/>")
        Dir.children(root).should eq([File.basename(path)])
      end
    end
  end

  describe "written bytes" do
    it "writes multi-byte and empty content byte for byte" do
      Dir.mktmpdir do |dir|
        big = "héllo 화로 \u{1F525}\n" * 5000
        {"" => "empty", "한글 ✓\n" => "small", big => "big"}.each do |content, name|
          atomic = File.join(dir, "#{name}-atomic.html")
          fresh = File.join(dir, "#{name}-new.html")
          Hwaro::Utils::FileSafe.atomic_write(atomic, content)
          Hwaro::Utils::FileSafe.write_new(fresh, content)

          File.read(atomic).should eq(content)
          File.read(fresh).should eq(content)
          File.size(fresh).should eq(content.bytesize)
        end
      end
    end
  end

  describe ".atomic_write_through_links" do
    it "writes to the target of a symlink and keeps the link" do
      posix_only!("symlinks")
      Dir.mktmpdir do |root|
        real = File.join(root, "real.md")
        link = File.join(root, "link.md")
        File.write(real, "old")
        File.symlink("real.md", link)
        Hwaro::Utils::FileSafe.atomic_write_through_links(link, "new")
        File.symlink?(link).should be_true
        File.read(real).should eq("new")
      end
    end

    it "creates the target of a dangling symlink" do
      posix_only!("symlinks")
      Dir.mktmpdir do |root|
        link = File.join(root, "link.md")
        File.symlink("missing.md", link)
        Hwaro::Utils::FileSafe.atomic_write_through_links(link, "made")
        File.symlink?(link).should be_true
        File.read(File.join(root, "missing.md")).should eq("made")
      end
    end

    # Regression: the rename landed a fresh umask-mode file, so
    # `tool agents-md --write --force` turned a private 0600 AGENTS.md into
    # 0644 (and `tool platform --force` reset its config the same way).
    it "keeps the permissions of the file it replaces, through a link too" do
      posix_only!("chmod")
      Dir.mktmpdir do |root|
        real = File.join(root, "real.md")
        link = File.join(root, "link.md")
        File.write(real, "old")
        File.chmod(real, 0o600)
        File.symlink("real.md", link)
        Hwaro::Utils::FileSafe.atomic_write_through_links(link, "new")
        File.read(real).should eq("new")
        File.info(real).permissions.value.should eq(0o600)
      end
    end
  end

  describe ".write_new" do
    it "writes content to a new file without a temp sibling" do
      Dir.mktmpdir do |root|
        path = File.join(root, "index.html")
        Hwaro::Utils::FileSafe.write_new(path, "<p>hello</p>")
        File.read(path).should eq("<p>hello</p>")
        Dir.children(root).should eq(["index.html"])
      end
    end

    it "replaces an unexpected symlink without writing through it" do
      Dir.mktmpdir do |root|
        target = File.join(root, "static.html")
        path = File.join(root, "index.html")
        File.write(target, "original")
        File.symlink(target, path)
        Hwaro::Utils::FileSafe.write_new(path, Bytes[0, 255])
        File.read(target).should eq("original")
        File.symlink?(path).should be_false
        File.read(path).to_slice.should eq(Bytes[0, 255])
      end
    end

    it "creates an empty file with the same permissions as File.write" do
      Dir.mktmpdir do |root|
        reference = File.join(root, "reference")
        path = Path[root] / "index.html"
        File.write(reference, "")
        Hwaro::Utils::FileSafe.write_new(path, "")
        File.size(path).should eq(0)
        File.info(path).permissions.should eq(File.info(reference).permissions)
      end
    end

    it "raises the classified error when a directory stands at the target" do
      Dir.mktmpdir do |root|
        path = File.join(root, "sitemap.xml")
        Dir.mkdir(path)
        error = expect_raises(Hwaro::HwaroError) { Hwaro::Utils::FileSafe.write_new(path, "<urlset/>") }
        error.code.should eq(Hwaro::Errors::HWARO_E_IO)
        error.message.to_s.should contain("a directory already exists")
      end
    end
  end

  # Characterisation coverage: `atomic_copy` is introduced by this fix, so
  # these examples cannot be run against the pre-fix tree. The pre-fix proof
  # for the defect it serves (a reader seeing a half-written file) is
  # end-to-end in spec/functional/parallel_write_race_spec.cr and
  # spec/unit/phases_write_spec.cr, which fail without it.
  describe ".atomic_copy" do
    it "copies to a new destination" do
      Dir.mktmpdir do |root|
        src = File.join(root, "src.css")
        dest = File.join(root, "dest.css")
        File.write(src, "a{color:red}")

        Hwaro::Utils::FileSafe.atomic_copy(src, dest)
        File.read(dest).should eq("a{color:red}")
        Dir.glob(File.join(root, "*.tmp")).should be_empty
      end
    end

    it "copies to a destination whose name is close to NAME_MAX" do
      posix_only!("Windows caps the whole path at 260 characters")
      Dir.mktmpdir do |root|
        src = File.join(root, "src.bin")
        dest = File.join(root, "#{"c" * 250}.bin")
        File.write(src, "bytes")

        Hwaro::Utils::FileSafe.atomic_copy(src, dest)
        File.read(dest).should eq("bytes")
        Dir.children(root).sort.should eq(["src.bin", File.basename(dest)].sort)
      end
    end

    # The race window itself is not deterministic in a spec, so the invariant
    # is asserted through the property that produces it: a reader holding the
    # destination open across a replacement must keep seeing one complete
    # revision. That holds for temp-file-plus-rename and fails for the
    # truncate-and-stream `FileUtils.cp` this replaces. Both revisions are the
    # same length so only atomicity can satisfy the assertion.
    it "replaces an existing destination without truncating it in place" do
      posix_only!("Windows can't rename over a file that is open")
      Dir.mktmpdir do |root|
        src = File.join(root, "src.css")
        dest = File.join(root, "dest.css")
        old_bytes = "a{color:red }" * 20_000
        new_bytes = "a{color:blue}" * 20_000
        File.write(src, old_bytes)
        Hwaro::Utils::FileSafe.atomic_copy(src, dest)

        reader = File.open(dest)
        begin
          File.write(src, new_bytes)
          Hwaro::Utils::FileSafe.atomic_copy(src, dest)

          reader.gets_to_end.should eq(old_bytes)
        ensure
          reader.close
        end

        File.read(dest).should eq(new_bytes)
        Dir.glob(File.join(root, "*.tmp")).should be_empty
      end
    end

    # Parity with `FileUtils.cp`, which copies INTO a directory of that name.
    it "copies into a destination directory" do
      Dir.mktmpdir do |root|
        src = File.join(root, "logo.png")
        dest_dir = File.join(root, "images")
        Dir.mkdir_p(dest_dir)
        File.write(src, "bytes")

        Hwaro::Utils::FileSafe.atomic_copy(src, dest_dir)
        File.read(File.join(dest_dir, "logo.png")).should eq("bytes")
      end
    end

    it "requires a file destination when directory copying is disabled" do
      Dir.mktmpdir do |root|
        src = File.join(root, "logo.png")
        dest = File.join(root, "images")
        Dir.mkdir(dest)
        File.write(src, "bytes")

        expect_raises(File::Error) do
          Hwaro::Utils::FileSafe.atomic_copy(src, dest, into_directory: false)
        end
        Dir.children(dest).should be_empty
        Dir.glob(File.join(root, "*.tmp")).should be_empty
      end
    end

    it "leaves the destination and no temp file behind when the source is missing" do
      Dir.mktmpdir do |root|
        dest = File.join(root, "dest.txt")
        File.write(dest, "old")

        expect_raises(File::NotFoundError) do
          Hwaro::Utils::FileSafe.atomic_copy(File.join(root, "missing.txt"), dest)
        end

        File.read(dest).should eq("old")
        Dir.glob(File.join(root, "*.tmp")).should be_empty
      end
    end
  end

  # A temp name derived from the full target basename pushed any legal name
  # within ~22 bytes of NAME_MAX (255) over it, so ENAMETOOLONG aborted the
  # whole Write phase for a file whose own name was fine.
  describe "long file names" do
    it "atomic_write publishes a name close to NAME_MAX" do
      posix_only!("Windows caps the whole path at 260 characters")
      Dir.mktmpdir do |root|
        path = File.join(root, "#{"a" * 240}.png")
        Hwaro::Utils::FileSafe.atomic_write(path, "x")
        File.read(path).should eq("x")
        Dir.children(root).should eq([File.basename(path)])
      end
    end

    it "atomic_copy publishes a name close to NAME_MAX" do
      posix_only!("Windows caps the whole path at 260 characters")
      Dir.mktmpdir do |root|
        src = File.join(root, "src.png")
        File.write(src, "x")
        dest = File.join(root, "#{"b" * 240}.png")
        Hwaro::Utils::FileSafe.atomic_copy(src, dest)
        File.read(dest).should eq("x")
        Dir.children(root).sort!.should eq([File.basename(dest), "src.png"].sort!)
      end
    end
  end

  describe "interrupted temp files" do
    it "recognises exactly the names temp_path produces" do
      name = File.basename(Hwaro::Utils::FileSafe.temp_path("/x/y.html"))
      Hwaro::Utils::FileSafe.temp_name?(name).should be_true
      Hwaro::Utils::FileSafe.temp_name?("hwaro-12-34.tmp").should be_true
      Hwaro::Utils::FileSafe.temp_name?("hwaro-12-34.tmp.bak").should be_false
      Hwaro::Utils::FileSafe.temp_name?("my-hwaro-12-34.tmp").should be_false
      Hwaro::Utils::FileSafe.temp_name?("hwaro-x-34.tmp").should be_false
    end

    it "sweep_dead_temps removes only temps of processes that are gone" do
      Dir.mktmpdir do |root|
        Dir.mkdir_p(File.join(root, "a", "b"))
        dead = File.join(root, "a", "b", "hwaro-2147483646-1.tmp")
        own = File.join(root, "a", "hwaro-#{Process.pid}-1.tmp")
        user = File.join(root, "a", "hwaro-notes.tmp")
        [dead, own, user].each { |f| File.write(f, "x") }
        Hwaro::Utils::FileSafe.sweep_dead_temps(root)
        File.exists?(dead).should be_false
        File.exists?(own).should be_true
        File.exists?(user).should be_true
      end
    end
  end
end
