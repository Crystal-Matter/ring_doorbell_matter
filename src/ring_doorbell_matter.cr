require "log"
require "yaml"
require "json"
require "base64"
require "digest/sha256"
require "matter"
require "ring_doorbell"

module RingDoorbellMatter
  Log = ::Log.for("ring_doorbell")

  VERSION = {{ `shards version "#{__DIR__}"`.chomp.stringify }}

  # Matter's SoftwareVersion: 1.4.2 is 1_004_002, so every release increases it
  SOFTWARE_VERSION = VERSION.split('.').first(3).map(&.to_u32).reduce(0_u32) { |total, part| total * 1000 + part }
end

require "./ring_doorbell_matter/config"
require "./ring_doorbell_matter/login"
require "./ring_doorbell_matter/controller"
require "./ring_doorbell_matter/account"
require "./ring_doorbell_matter/bridge"
