#!/usr/bin/env ruby
# frozen_string_literal: true

# bump.rb — refill Formula/tebako.rb for a tebako release:
#
#   ruby tools/bump.rb 2.8.17
#
# Fetches each asset's write-once <asset>.sha256 sidecar (the release
# asset naming is the contract: <binary>-<version>-<platform>, the preload
# shim carrying its library extension — tebako#1099; the aggregate
# SHA256SUMS monolith is retired, tebako#1323) and rewrites the formula's
# version line and every sha256 in place. The formula covers five
# binaries + the preload shim × four platforms (macos-arm64, macos-x86_64,
# linux-gnu-arm64, linux-gnu-x86_64); every one of the 24 sidecars must
# fetch and agree on its asset name or the run aborts naming what is missing. (A
# release predating the shim asset therefore aborts — the formula's
# PRELOAD_SINCE gate is what keeps an older pin installable.)

require "net/http"
require "uri"

VERSION = ARGV.first or abort "usage: ruby tools/bump.rb <version>   (e.g. 2.8.17)"
ROOT = File.expand_path("..", __dir__)
FORMULA = File.join(ROOT, "Formula", "tebako.rb")
BINARIES = %w[tebako tebako-pkg tfs tebako-shim tebako-bootstrap libtfs_preload].freeze
PLATFORMS = %w[macos-arm64 macos-x86_64 linux-gnu-arm64 linux-gnu-x86_64].freeze

# The released asset's file name for a (binary, platform) — the preload
# shim carries .dylib/.so, everything else is suffix-free.
asset_name = lambda do |binary, platform|
  next "#{binary}-#{VERSION}-#{platform}" if binary != "libtfs_preload"

  ext = platform.start_with?("macos") ? ".dylib" : ".so"
  "#{binary}-#{VERSION}-#{platform}#{ext}"
end

def get(url, redirects = 3)
  uri = URI(url)
  res = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.get(uri.request_uri) }
  return res.body if res.is_a?(Net::HTTPSuccess)
  return get(res["location"], redirects - 1) if res.is_a?(Net::HTTPRedirection) && redirects.positive? && res["location"]

  abort "GET #{url} → #{res.code} (is the release published?)"
end

base_url = "https://github.com/tamatebako/tebako/releases/download/v#{VERSION}"

sums = {}
BINARIES.product(PLATFORMS).each do |binary, platform|
  name = asset_name.call(binary, platform)
  body = get("#{base_url}/#{name}.sha256")
  sha, file = body.strip.split(/\s+/, 2)
  unless sha&.match?(/\A[0-9a-f]{64}\z/) && file == name
    abort "#{name}.sha256 is malformed: #{body.strip.inspect}"
  end
  sums[name] = sha
end

text = File.read(FORMULA)
replaced = 0
BINARIES.product(PLATFORMS).each do |binary, platform|
  want = sums.fetch(asset_name.call(binary, platform))
  # The asset name appears in the url; its sha256 sits on the same line
  # (the resource one-liners, which interpolate the `ver` local) or on
  # the immediately following line (the bare url + sha256 pair, which
  # interpolates `version` at formula scope). Each (binary, platform)
  # pair occurs exactly once in the formula.
  pattern = /(#{Regexp.escape(binary)}-\#\{ver(?:sion)?\}-#{Regexp.escape(platform)}[^\n]*(?:\n\s*)?sha256 ")[0-9a-f]{64}"/
  if text.sub!(pattern) { "#{Regexp.last_match(1)}#{want}\"" }
    replaced += 1
  else
    abort "no sha256 slot found for #{binary}-#{platform} in the formula"
  end
end

abort "expected 24 sha256 replacements, made #{replaced}" unless replaced == 24

text = text.sub(/version "[0-9.]+"/, %(version "#{VERSION}"))
  .sub(/sha256s are the release sidecars of v[0-9.]+/, "sha256s are the release sidecars of v#{VERSION}")
File.write(FORMULA, text)
puts "Formula/tebako.rb → v#{VERSION} (#{replaced} sha256s refilled)"
