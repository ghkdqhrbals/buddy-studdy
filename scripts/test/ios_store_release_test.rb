# frozen_string_literal: true

require "minitest/autorun"
require_relative "../ios-store-release"

class IOSStoreReleaseTest < Minitest::Test
  def setup
    @version = {
      "attributes" => {"platform" => "IOS", "versionString" => "1.3.2", "appVersionState" => "READY_FOR_DISTRIBUTION"},
      "relationships" => {"build" => {"data" => {"id" => "selected"}}}
    }
    @build = {"type" => "builds", "id" => "selected", "attributes" => {"version" => "129", "processingState" => "VALID"}}
    @response = {"data" => [@version], "included" => [
      {"type" => "builds", "id" => "different", "attributes" => {"version" => "130", "processingState" => "VALID"}},
      @build
    ]}
    @client = IOSStoreRelease.allocate
    response = @response
    @client.define_singleton_method(:find_app) do |bundle|
      raise "wrong app" unless bundle == "io.github.ghkdqhrbals.StudyMate"
      {"id" => "6774108938"}
    end
    @client.define_singleton_method(:request) do |method, path, query:|
      raise "unexpected API call" unless method == :get && path == "/v1/apps/6774108938/appStoreVersions"
      raise "wrong query" unless query["filter[platform]"] == "IOS" && query["filter[versionString]"] == "1.3.2"
      response
    end
  end

  def test_reads_the_selected_release_not_newest_upload
    assert_equal "129", @client.released_build("1.3.2")
    @version["attributes"].delete("appVersionState")
    @version["attributes"]["appStoreState"] = "READY_FOR_SALE"
    assert_equal "129", @client.released_build("1.3.2")
  end

  def test_rejects_review_pending_rejected_and_nonpublic
    %w[PREPARE_FOR_SUBMISSION IN_REVIEW PENDING_DEVELOPER_RELEASE PROCESSING_FOR_DISTRIBUTION REJECTED].each do |state|
      @version["attributes"]["appVersionState"] = state
      assert_raises(RuntimeError) { @client.released_build("1.3.2") }
    end
  end

  def test_rejects_unrelated_platform_version_or_ambiguous_release
    @version["attributes"]["platform"] = "TV_OS"
    assert_raises(RuntimeError) { @client.released_build("1.3.2") }
    @version["attributes"].update("platform" => "IOS", "versionString" => "1.3.1")
    assert_raises(RuntimeError) { @client.released_build("1.3.2") }
    @version["attributes"]["versionString"] = "1.3.2"
    @response["data"] << @version
    assert_raises(RuntimeError) { @client.released_build("1.3.2") }
  end

  def test_requires_the_linked_valid_build
    @build["attributes"]["processingState"] = "PROCESSING"
    assert_raises(RuntimeError) { @client.released_build("1.3.2") }
    @build["attributes"]["processingState"] = "VALID"
    @version["relationships"].clear
    assert_raises(RuntimeError) { @client.released_build("1.3.2") }
  end

  def test_rejects_injection_into_workflow_output
    assert_raises(ArgumentError) { @client.released_build("1.3.2\nextra=true") }
    @build["attributes"]["version"] = "129\nextra=true"
    assert_raises(RuntimeError) { @client.released_build("1.3.2") }
  end
end
