#!/usr/bin/env ruby
# frozen_string_literal: true

require "time"
require_relative "lib/testflight_build_notes"

# Read-only. Resolve the binary Apple actually selected, not the most recent
# TestFlight upload or the branch currently checked out by this workflow.
class IOSStoreRelease < TestFlightBuildNotes::AppStoreConnectClient
  APP_ID = "6774108938"
  BUNDLE = "io.github.ghkdqhrbals.StudyMate"
  PUBLIC_STATES = %w[READY_FOR_SALE READY_FOR_DISTRIBUTION].freeze

  def released_build(version)
    raise ArgumentError, "Invalid iOS version" unless /\A[0-9]{1,6}(?:\.[0-9]{1,6}){1,2}\z/.match?(version)
    app = find_app(BUNDLE)
    raise "Unexpected App Store identity" unless app.fetch("id") == APP_ID
    response = request(:get, "/v1/apps/#{APP_ID}/appStoreVersions", query: {
      "filter[platform]" => "IOS", "filter[versionString]" => version, "include" => "build", "limit" => "10"
    })
    versions = response.fetch("data").select do |item|
      attributes = item.fetch("attributes")
      attributes["platform"] == "IOS" && attributes["versionString"] == version &&
        PUBLIC_STATES.include?(attributes["appVersionState"] || attributes["appStoreState"])
    end
    raise "No unique released iOS version for #{version}" unless versions.one?

    selected_id = versions.first.dig("relationships", "build", "data", "id")
    builds = response.fetch("included", []).select do |item|
      selected_id && item["type"] == "builds" && item["id"] == selected_id &&
        item.dig("attributes", "processingState") == "VALID"
    end
    raise "Could not verify the selected build" unless builds.one?
    build = builds.first.dig("attributes", "version")
    raise "Invalid iOS build" unless /\A[1-9][0-9]{0,11}\z/.match?(build)

    build
  end
end

if $PROGRAM_NAME == __FILE__
  client = IOSStoreRelease.new(
    key_id: ENV.fetch("APPSTORE_CONNECT_KEY_ID"),
    issuer_id: ENV.fetch("APPSTORE_CONNECT_ISSUER_ID"),
    private_key_path: ENV.fetch("APPSTORE_CONNECT_PRIVATE_KEY_PATH")
  )
  puts client.released_build(ENV.fetch("RELEASE_VERSION"))
end
