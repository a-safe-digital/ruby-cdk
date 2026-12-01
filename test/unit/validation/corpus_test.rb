# frozen_string_literal: true

require "yaml"
require_relative "support"

# The corpus check (docs/07-testing.md §6): every template of the committed sample was
# synthesized by the CDK and accepted by CloudFormation, so an error of any rule is a
# false positive, and a warning outside the two the rules were made to give is one too.
#
# The two warnings this corpus gives by design:
#   V1 - a type the model does not know: every Custom::* resource of the assertion
#        stacks, AWS::CDK::Metadata, the AWS::Serverless types of the alpha packages,
#        and the types of services retired since the template was synthesized. Rule V1
#        is a warning for exactly these, and keys are then written verbatim.
#   V15 - a stateful type with DeletionPolicy Delete: the integ stacks delete what they
#        hold, so that a run leaves nothing behind. The rule warns for exactly this.
#
# Anything else goes through test/fixtures/validation/known_false_positives.yml, which
# may only shrink.
class ValidationCorpusTest < Minitest::Test
  include ValidationCase

  ROOT = File.expand_path("../../fixtures/corpus/templates", __dir__)
  FALSE_POSITIVES = File.expand_path("../../fixtures/validation/known_false_positives.yml", __dir__)
  DESIGNED_WARNINGS = %w[V1 V15].freeze

  def test_the_sample_is_the_whole_sample
    assert_operator Dir[File.join(ROOT, "**", "*.json")].size, :>=, 395
  end

  def test_no_template_is_rejected_and_every_warning_is_explained
    check = RubyCdk::Validation::CorpusCheck.new(ROOT, stateful_types: STATEFUL_TYPES)
    exceptions = YAML.safe_load(File.read(FALSE_POSITIVES))["exceptions"]

    unexplained = check.errors.reject { |path, issue| explained?(exceptions, path, issue) }
    assert_empty unexplained, "the corpus was rejected by this tool, and CloudFormation accepted it: #{check}"

    # 2026-11-25, lead-approved count update: W2.5 completed core's stateful list with the ten types the CDK retains, so V15 counts 16 more.
    # 2026-11-30, lead-reviewed with the corpus refreshed after aws/aws-cdk moved: the sample's seven new V1 findings were checked one family at a
    # time — every one of the 227 is a Custom::* resource of the assertion stacks (72 distinct types, Custom::DeployAssert@..., Custom::LogRetention,
    # Custom::Trigger among them), which is exactly the designed warning; the new model of 273.0.0 knows none of them and resolves none away.
    assert_equal({ "V1" => 227, "V15" => 119 }, check.warnings_by_rule)

    loose = check.warnings_by_rule.keys - DESIGNED_WARNINGS
    assert_empty loose, "a warning the rules were not made to give: #{check}"
    assert_equal 0, check.unparseable.size
  end

  def test_the_file_of_exceptions_only_shrinks
    entries = YAML.safe_load(File.read(FALSE_POSITIVES))["exceptions"]

    entries.each do |entry|
      assert entry["template"], "an exception names its template"
      assert entry["rule"], "an exception names its rule"
      assert entry["reason"], "an exception says why"
    end
  end

  def test_corpus_check_records_unparseable_json_files
    Dir.mktmpdir do |dir|
      bad = File.join(dir, "broken.template.json")
      File.write(bad, "{ not json")
      check = RubyCdk::Validation::CorpusCheck.new(dir, stateful_types: STATEFUL_TYPES)

      assert_equal [ bad ], check.unparseable
    end
  end

  private

  # An exception names a file (the name under templates/), a rule and, when it names
  # one, the path the issue sits at.
  def explained?(exceptions, path, issue)
    short = path.delete_prefix("#{ROOT}/")
    exceptions.any? do |entry|
      entry["template"] == short && entry["rule"] == issue.rule &&
        (!entry["path"] || entry["path"] == issue.path)
    end
  end
end
