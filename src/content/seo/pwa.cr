require "json"
require "uri"
require "digest/sha1"
require "../../models/config"
require "../../models/site"
require "../../utils/logger"
require "../../utils/path_utils"
require "../../utils/text_utils"
require "../processors/image_processor"

module Hwaro
  module Content
    module Seo
      class Pwa
        # The files `generate` writes under the current config (none when
        # disabled).
        def self.published_outputs(config : Models::Config, output_dir : String) : Array(String)
          return [] of String unless config.pwa.enabled
          [File.join(output_dir, "manifest.json"), File.join(output_dir, "sw.js")]
        end

        # `localize` maps an external precache URL to its `[privacy]` local
        # copy (nil = keep it external).
        def self.generate(site : Models::Site, output_dir : String, verbose : Bool = false, localize : (String -> String?)? = nil)
          return unless site.config.pwa.enabled

          generate_manifest(site, output_dir, verbose)
          generate_service_worker(site, output_dir, verbose, localize)
        end

        private def self.generate_manifest(site : Models::Site, output_dir : String, verbose : Bool)
          config = site.config
          pwa = config.pwa

          icons = pwa.icons.map do |icon_path|
            size = icon_size(icon_path, output_dir)
            url_path = config.with_base_path(normalize_icon_path(icon_path))
            {
              "src"   => url_path,
              "sizes" => size,
              "type"  => mime_type_for(icon_path),
            }
          end

          manifest = JSON.build do |json|
            json.object do
              json.field "name", pwa.name || config.title
              json.field "short_name", pwa.short_name || pwa.name || config.title
              json.field "description", config.description unless config.description.empty?
              json.field "start_url", config.with_base_path(pwa.start_url)
              json.field "display", pwa.display
              json.field "theme_color", pwa.theme_color
              json.field "background_color", pwa.background_color

              unless icons.empty?
                json.field "icons" do
                  json.array do
                    icons.each do |icon|
                      json.object do
                        json.field "src", icon["src"]
                        json.field "sizes", icon["sizes"]
                        json.field "type", icon["type"]
                      end
                    end
                  end
                end
              end
            end
          end

          path = File.join(output_dir, "manifest.json")
          Hwaro::Utils::FileSafe.atomic_write(path, manifest)
          Logger.action :create, path if verbose
          Logger.info "  Generated manifest.json"
        end

        private def self.generate_service_worker(site : Models::Site, output_dir : String, verbose : Bool, localize : (String -> String?)? = nil)
          config = site.config
          pwa = config.pwa

          # Resolve the launch URL against base_url's path so the precache key
          # and the navigation fallback match what the page actually loads from
          # on a subpath deployment (e.g. `/myrepo/` rather than `/`).
          base_path = config.base_path
          resolved_start = canonical_precache_url(config.with_base_path(pwa.start_url), output_dir, base_path)

          # Build precache URL list (each entry is a site-internal root-relative
          # path that must carry the subpath prefix, same as start_url).
          precache_urls = pwa.precache_urls.map do |url|
            canonical_precache_url(localize.try(&.call(url)) || config.with_base_path(url), output_dir, base_path)
          end.uniq!
          precache_urls << resolved_start unless precache_urls.includes?(resolved_start)
          resolved_offline = pwa.offline_page.try do |offline|
            canonical_precache_url(config.with_base_path(offline), output_dir, base_path)
          end
          if resolved_offline
            precache_urls << resolved_offline unless precache_urls.includes?(resolved_offline)
          end

          # sw.js can never precache itself: on a clean build the file does
          # not exist yet (so it would be dropped), and on a warm build the
          # hash below would fold the PREVIOUS build's sw.js bytes into
          # CACHE_NAME — changing sw.js, which changes the next build's
          # hash, churning the cache name forever.
          worker_path = File.expand_path(File.join(output_dir, "sw.js"))

          # cache.addAll() is all-or-nothing: a single 404 aborts the whole
          # service-worker install. Drop any site-internal precache URL whose
          # resolved output file does not exist (external http(s):// URLs are
          # not our files, so we trust them) but always keep the launch URL.
          files = {} of String => String
          precache_urls.select! do |u|
            next true if external_url?(u)
            file = precache_file_path(u, output_dir, base_path)
            if File.expand_path(file) == worker_path
              Logger.warn "PWA: sw.js cannot precache itself — dropping #{u.inspect} from the sw.js precache list"
              false
            elsif u == resolved_start || File.file?(file)
              files[u] = file
              true
            else
              Logger.warn "PWA: precache URL #{u.inspect} has no matching output file — dropping it from sw.js precache (cache.addAll is all-or-nothing)"
              false
            end
          end

          precache_json = String.build do |io|
            precache_urls.join(io, ",\n  ") { |url, buffer| url.inspect(buffer) }
          end

          # Use the same valid URLs for the offline fallback as for precache.
          if resolved_offline && !precache_urls.includes?(resolved_offline)
            Logger.warn "PWA: offline_page #{resolved_offline.inspect} is not precached — falling back to start_url #{resolved_start.inspect}"
            resolved_offline = nil
          end
          offline_url = (resolved_offline || resolved_start).inspect
          root_url = resolved_start.inspect
          # Derive the cache name from the precached URLs AND the bytes of the
          # files they reference, rather than the build clock. Identical content
          # yields a byte-identical sw.js across builds (determinism), while an
          # edit to any precached page/asset changes the hash and busts the
          # cache on deploy (correct invalidation). The PWA hook runs after the
          # render/write phase, so the precached output files already exist.
          #
          # `[csp]` injects its `<meta>` (every page in meta mode, a page no
          # `_headers` rule can match in headers mode) after this runs, so a
          # `--cache` hit's page still carries the previous build's: hash the
          # pages without it, and fold the policy config in instead so a
          # directive change still busts the cache.
          csp = config.csp.enabled
          cache_hash = Digest::SHA1.hexdigest do |ctx|
            ctx.update(pwa.cache_strategy)
            ctx.update("\ncsp:#{config.csp.directives.to_a}") if csp
            precache_urls.each do |u|
              ctx.update("\n")
              ctx.update(u)
              next unless fpath = files[u]?
              next unless File.file?(fpath)
              # CSP only rewrites .html pages. Stream everything else verbatim,
              # including assets that happen to contain a CSP meta tag.
              if csp && fpath.ends_with?(".html")
                Core::Build::Csp.each_without_meta(File.read(fpath)) { |bytes| ctx.update(bytes) }
              else
                ctx.file(fpath)
              end
            end
          end
          cache_version = cache_hash[0, 12]

          fetch_handler = case pwa.cache_strategy
                          when "network-first"
                            network_first_handler(offline_url, root_url)
                          when "stale-while-revalidate"
                            stale_while_revalidate_handler(offline_url, root_url)
                          else
                            cache_first_handler(offline_url, root_url)
                          end

          sw_content = <<-JS
            const CACHE_PREFIX = 'hwaro-' + encodeURIComponent(self.registration.scope) + ':';
            const CACHE_NAME = CACHE_PREFIX + '#{cache_version}';
            const matchCached = request => caches.match(request, { cacheName: CACHE_NAME });
            const PRECACHE_URLS = [
              #{precache_json}
            ];

            self.addEventListener('install', event => {
              event.waitUntil(
                caches.open(CACHE_NAME).then(cache => cache.addAll(PRECACHE_URLS))
              );
            });

            self.addEventListener('activate', event => {
              event.waitUntil(
                caches.keys().then(names =>
                  Promise.all(
                    names.filter(name => name.startsWith(CACHE_PREFIX) && name !== CACHE_NAME)
                         .map(name => caches.delete(name))
                  )
                )
              );
            });

            #{fetch_handler}
            JS

          path = File.join(output_dir, "sw.js")
          Hwaro::Utils::FileSafe.atomic_write(path, sw_content)
          Logger.action :create, path if verbose
          Logger.info "  Generated sw.js"
        end

        # --- Fetch handler strategies ---

        private def self.cache_first_handler(offline_url : String, root_url : String) : String
          <<-JS
            self.addEventListener('fetch', event => {
              if (event.request.method !== 'GET') return;
              if (event.request.mode === 'navigate') {
                event.respondWith(
                  fetch(event.request).catch(() =>
                    matchCached(#{offline_url}).then(cached => cached || matchCached(#{root_url}))
                  )
                );
                return;
              }
              event.respondWith(
                matchCached(event.request).then(cached =>
                  cached || fetch(event.request).then(response => {
                    if (response.ok && response.type === 'basic') {
                      const clone = response.clone();
                      caches.open(CACHE_NAME).then(cache => cache.put(event.request, clone));
                    }
                    return response;
                  }).catch(() => matchCached(#{offline_url}))
                )
              );
            });
            JS
        end

        private def self.network_first_handler(offline_url : String, root_url : String) : String
          <<-JS
            self.addEventListener('fetch', event => {
              if (event.request.method !== 'GET') return;
              event.respondWith(
                fetch(event.request).then(response => {
                  if (response.ok && response.type === 'basic') {
                    const clone = response.clone();
                    caches.open(CACHE_NAME).then(cache => cache.put(event.request, clone));
                  }
                  return response;
                }).catch(() =>
                  matchCached(event.request).then(cached =>
                    cached || (event.request.mode === 'navigate'
                      ? matchCached(#{offline_url}).then(offline => offline || matchCached(#{root_url}))
                      : undefined)
                  )
                )
              );
            });
            JS
        end

        # Navigations go to the network first, like the cache-first handler:
        # serving them stale-while-revalidate showed every precached (or
        # previously visited) page from the old cache after a deploy.
        private def self.stale_while_revalidate_handler(offline_url : String, root_url : String) : String
          <<-JS
            self.addEventListener('fetch', event => {
              if (event.request.method !== 'GET') return;
              if (event.request.mode === 'navigate') {
                event.respondWith(
                  fetch(event.request).catch(() =>
                    matchCached(#{offline_url}).then(cached => cached || matchCached(#{root_url}))
                  )
                );
                return;
              }
              event.respondWith(
                matchCached(event.request).then(cached => {
                  const fetchPromise = fetch(event.request).then(response => {
                    if (response.ok && response.type === 'basic') {
                      const clone = response.clone();
                      caches.open(CACHE_NAME).then(cache => cache.put(event.request, clone));
                    }
                    return response;
                  }).catch(() => undefined);
                  return cached || fetchPromise;
                })
              );
            });
            JS
        end

        # True for external absolute URLs we don't control (no local file to
        # validate or hash).
        private def self.external_url?(url : String) : Bool
          url.starts_with?("http://") || url.starts_with?("https://")
        end

        # Precache the final URL for a directory. Browsers cannot use a
        # cached response that followed a redirect for offline navigation.
        private def self.canonical_precache_url(url : String, output_dir : String, base_path : String) : String
          # Cache Storage matches requests without fragments. Normalize them
          # before deduplication so cache.addAll() never sees the same key twice.
          if fragment = url.byte_index('#')
            url = url.byte_slice(0, fragment)
          end
          return url if external_url?(url)
          suffix_at = url.byte_index('?')
          path = suffix_at ? url.byte_slice(0, suffix_at) : url
          return url if path.ends_with?('/')
          dir = precache_relative_path(path, base_path)
          return url unless File.file?(File.join(output_dir, dir, "index.html"))
          suffix_at ? "#{path}/#{url.byte_slice(suffix_at)}" : "#{path}/"
        end

        # Map a site-internal URL to its output file.
        # The query/fragment never names a file, and a percent-encoded path
        # (the form a browser address bar copies) names the decoded file.
        private def self.precache_file_path(url : String, output_dir : String, base_path : String) : String
          rel = precache_relative_path(Utils::TextUtils.without_query_or_fragment(url), base_path)
          fpath = File.join(output_dir, rel)
          fpath = File.join(fpath, "index.html") if rel.empty? || rel.ends_with?('/')
          fpath
        end

        private def self.precache_relative_path(url_path : String, base_path : String) : String
          URI.decode(Utils::PathUtils.strip_url_base_path(url_path, base_path)).lchop('/')
        end

        # Extensions whose intrinsic size can be read from the file header.
        MEASURABLE_ICON_EXTS = {".png", ".jpg", ".jpeg", ".bmp", ".gif", ".webp"}

        # Resolve an icon's declared `sizes`. Prefer the real pixel dimensions
        # read from the image header so a 200x60 logo isn't mislabeled
        # "512x512"; fall back to the filename heuristic only when the bytes
        # cannot be measured.
        #
        # The measurement used to be PNG-only, so a JPEG icon fell through to
        # the filename heuristic: `tiny.jpg` (100x100) was published as
        # `"sizes": "512x512"` and `logo-2024.jpg` as `"2024x2024"`. Browsers
        # pick the install icon by the declared `sizes`, so the lie is what
        # ships to the home screen.
        private def self.icon_size(icon_path : String, output_dir : String) : String
          ext = File.extname(icon_path).downcase
          # A scalable icon has no pixel size; `any` is the manifest spec's
          # spelling for it and is what makes it eligible at every size. That
          # holds for a remote SVG too — no bytes are needed to know it.
          return "any" if ext == ".svg"
          # A remote icon (http(s)://) has no local file to read — use the
          # filename heuristic directly instead of warning on every build.
          if MEASURABLE_ICON_EXTS.includes?(ext) && !external_url?(icon_path)
            if dims = Processors::ImageProcessor.dimensions(resolve_icon_file(icon_path, output_dir))
              return "#{dims[0]}x#{dims[1]}"
            end
            Logger.warn "PWA: could not read image dimensions for icon #{icon_path.inspect}; falling back to filename-derived size #{extract_icon_size(icon_path).inspect}"
          end
          extract_icon_size(icon_path)
        end

        # Map an icon path (config value) to the built output file it lands at.
        # `static/foo.png` and `/foo.png` both copy to `<output>/foo.png`.
        private def self.resolve_icon_file(icon_path : String, output_dir : String) : String
          rel = normalize_icon_path(icon_path).lchop('/')
          File.join(output_dir, rel)
        end

        # Normalize icon path to a URL path.
        # Strips "static/" prefix since Hwaro copies static/ contents to the output root.
        # Preserves absolute URLs (http:// or https://) as-is.
        private def self.normalize_icon_path(path : String) : String
          return path if path.starts_with?("http://") || path.starts_with?("https://")
          url = path.lchop("static/")
          url.starts_with?("/") ? url : "/#{url}"
        end

        # Extract icon size from filename convention (e.g., icon-192.png → "192x192")
        private def self.extract_icon_size(path : String) : String
          basename = File.basename(path, File.extname(path))
          if match = basename.match(/(\d+)x(\d+)/)
            "#{match[1]}x#{match[2]}"
          elsif match = basename.match(/(\d{2,4})/)
            "#{match[1]}x#{match[1]}"
          else
            "512x512"
          end
        end

        # Determine MIME type from file extension
        private def self.mime_type_for(path : String) : String
          case File.extname(path).downcase
          when ".png"          then "image/png"
          when ".jpg", ".jpeg" then "image/jpeg"
          when ".svg"          then "image/svg+xml"
          when ".webp"         then "image/webp"
          when ".gif"          then "image/gif"
          when ".ico"          then "image/x-icon"
          else                      "image/png"
          end
        end
      end
    end
  end
end
