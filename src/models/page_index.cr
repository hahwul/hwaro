require "crinja"
require "./page"

module Hwaro::Models
  # One route table for get_page and its build-cache dependencies. The slots
  # refer to site.pages in discovery order, not to a particular page value.
  # The page model is edited in place, so keep the old strings separately.
  class PageIndex
    @routes : Array({String, String})
    @positions : Hash(String, Int32)

    def initialize(pages : Array(Page))
      @routes = Array({String, String}).new(pages.size)
      @positions = Hash(String, Int32).new(initial_capacity: pages.size * 3)
      folded = [] of {String, Int32}
      pages.each_with_index do |page, i|
        path, url = page.path, page.url
        @routes << {path, url}
        short = url.rstrip('/') if url.bytesize > 1 && url.ends_with?('/')
        {path, url, short}.each do |key|
          next unless key
          @positions.put_if_absent(key, i)
          next if key.ascii_only?
          normalized = key.unicode_normalize(:nfc)
          folded << {normalized, i} unless key == normalized
        end
      end
      # First page wins within each spelling. Even a later exact key
      # outranks a normalized alias. Preserve dictionary iteration order.
      folded.each { |key, i| @positions.put_if_absent(key, i) }
    end

    def matches?(pages : Array(Page)) : Bool
      return false unless pages.size == @routes.size
      pages.each_with_index do |page, i|
        path, url = @routes[i]
        return false unless path == page.path && url == page.url
      end
      true
    end

    def position(key : String) : Int32?
      @positions[key]?
    end

    def resolve(target : String) : Int32?
      key = target.ascii_only? ? target : target.unicode_normalize(:nfc)
      @positions[key]? || @positions["/#{key.chomp(".markdown").chomp(".md")}/"]?
    end

    def size : Int32
      @positions.size
    end

    def dictionary(values : Array(Crinja::Value)) : Crinja::Dictionary
      map = Crinja::Dictionary.new(initial_capacity: size)
      @positions.each { |key, i| map[Crinja::Value.new(key)] = values[i] }
      map
    end

    # Only exposed to `site.pages | length` when no layout reads the list.
    class Count
      include Crinja::Object
      getter size : Int32

      def initialize(@size : Int32)
      end
    end

    # A lookup-only render can convert other pages on demand. Share the
    # resolved slots for this pass, including concurrent workers, but never
    # retain a page just because it read its own value through get_page.
    class Lookup
      include Crinja::Object

      @resolved = {} of Int32 => Crinja::Value
      @mutex = Mutex.new
      protected setter current : {Page, Crinja::Value?}?

      def initialize(@index : PageIndex, @pages : Array(Page), &@fetch : Page -> Crinja::Value)
      end

      def for_page(page : Page, value : Crinja::Value?) : Lookup
        # Shallow copy: workers share the same cache and its lock. The
        # active page belongs only to this template's variables.
        scoped = dup
        scoped.current = {page, value}
        scoped
      end

      def resolve(target : String) : Crinja::Value?
        i = @index.resolve(target) || return
        page = @pages[i]
        if (current = @current) && page.same?(current[0])
          # A projected page can contain navigation links and lack listing
          # fields. Convert it only if the template actually looks it up.
          if value = current[1]
            return value
          end
          value = @fetch.call(page)
          @current = {page, value}
          return value
        end
        @mutex.synchronize { @resolved[i] ||= @fetch.call(page) }
      end
    end

    # A render takes a fresh snapshot of the values, but shares the route
    # table until paths, URLs or membership change. Neither is mutated by
    # later edits, so concurrent readers always see one consistent pass.
    class Values
      include Crinja::Object

      def initialize(@index : PageIndex, @values : Array(Crinja::Value))
      end

      def []?(key : String) : Crinja::Value?
        @index.position(key).try { |i| @values[i] }
      end

      def resolve(target : String) : Crinja::Value?
        @index.resolve(target).try { |i| @values[i] }
      end

      def size : Int32
        @index.size
      end

      def crinja_attribute(attr : Crinja::Value) : Crinja::Value
        self[attr.to_s]? || Crinja::Value.new(Crinja::Undefined.new(attr.to_s))
      end

      def dictionary : Crinja::Dictionary
        @index.dictionary(@values)
      end
    end
  end
end
