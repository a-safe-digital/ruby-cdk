# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/deploy"

# The options of a deploy that are checked when they are built. The CDK runs
# its checks when a deploy starts, before it asks CloudFormation for anything
# (cdk-toolkit.ts:2469-2475 and util/cloudformation.ts, in aws/aws-cdk-cli at
# f7c9dca95f440a076c2abd61b66b984624b8548e); here they run where the options
# are built, which the command line reaches before it builds a client.
class DeployOptionsTest < Minitest::Test
  D = RubyCdk::Deploy

  # --- the SNS topic ARNs of --notification-arns

  def test_notification_arns_are_taken_as_they_are_given
    arns = [ "arn:aws:sns:eu-west-1:111122223333:Topic", "arn:aws-cn:sns:cn-north-1:123456789012:my-topic_2" ]

    assert_equal arns, D::DeployOptions.new(notification_arns: arns).notification_arns
  end

  def test_no_notification_arns_is_no_field_on_the_request
    assert_nil D::DeployOptions.new.notification_arns
  end

  def test_an_arn_that_is_not_an_sns_topic_arn_is_refused
    refused = {
      "arn:aws:sqs:eu-west-1:111122223333:Queue" => "another service",
      "arn:aws:sns:eu-west-1:111122223333:Topic:Extra" => "two resource segments",
      "arn:aws:sns:eu-west-1:account:Topic" => "an account that is not digits",
      "aws:sns:eu-west-1:111122223333:Topic" => "no arn prefix",
      "arn:aws:sns:eu_west_1:111122223333:Topic" => "an underscore in the region"
    }

    refused.each do |arn, why|
      error = assert_raises(RubyCdk::UsageError, why) { D::DeployOptions.new(notification_arns: [ arn ]) }

      assert_match(/Notification arn #{Regexp.escape(arn.inspect)} is not a valid arn for an SNS topic/, error.message, why)
    end
  end
end
