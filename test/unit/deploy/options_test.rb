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

  # --- the rollback configuration of the rollback-trigger flags

  def an_alarm_config(triggers:, monitoring_time_in_minutes: nil)
    D::RollbackConfiguration.new(triggers: triggers, monitoring_time_in_minutes: monitoring_time_in_minutes)
  end

  def test_a_rollback_configuration_is_taken_as_it_is_given
    config = an_alarm_config(
      triggers: [ "arn:aws:cloudwatch:eu-west-1:111122223333:alarm:High", "arn:aws:cloudwatch:eu-west-1:111122223333:alarm:Low" ],
      monitoring_time_in_minutes: 10
    )

    assert_equal config, D::DeployOptions.new(rollback_configuration: config).rollback_configuration
  end

  def test_a_rollback_configuration_that_clears_the_triggers_is_taken_as_it_is_given
    config = an_alarm_config(triggers: [])

    assert_equal config, D::DeployOptions.new(rollback_configuration: config).rollback_configuration
  end

  def test_no_rollback_configuration_manages_nothing
    assert_nil D::DeployOptions.new.rollback_configuration
  end

  def test_more_than_five_rollback_triggers_are_refused
    arns = Array.new(6) { |i| "arn:aws:cloudwatch:eu-west-1:111122223333:alarm:Alarm#{i}" }

    error = assert_raises(RubyCdk::UsageError) { D::DeployOptions.new(rollback_configuration: an_alarm_config(triggers: arns)) }

    assert_match(/a maximum of 5 rollback triggers can be specified, got 6/, error.message)
  end

  def test_a_rollback_trigger_that_is_not_a_cloudwatch_alarm_arn_is_refused
    [ "arn:aws:sns:eu-west-1:111122223333:Topic", "not an arn",
      "arn:aws:cloudwatch:eu-west-1:111122223333:metric:NotAnAlarm" ].each do |arn|
      error = assert_raises(RubyCdk::UsageError, arn) do
        D::DeployOptions.new(rollback_configuration: an_alarm_config(triggers: [ arn ]))
      end

      assert_match(/rollback trigger arn #{Regexp.escape(arn.inspect)} is not a valid CloudWatch alarm arn/, error.message, arn)
    end
  end

  def test_a_monitoring_time_that_is_not_a_whole_number_between_0_and_180_is_refused
    refused = {
      181 => "one minute too many",
      -1 => "a minute before the deployment",
      1.5 => "half a minute",
      "10" => "a word where a number belongs"
    }

    refused.each do |minutes, why|
      error = assert_raises(RubyCdk::UsageError, why) do
        D::DeployOptions.new(rollback_configuration: an_alarm_config(triggers: [], monitoring_time_in_minutes: minutes))
      end

      assert_match(/monitoring time must be a whole number between 0 and 180 minutes, got #{Regexp.escape(minutes.inspect)}/,
        error.message, why)
    end
  end

  def test_a_monitoring_time_of_zero_is_taken
    config = an_alarm_config(triggers: [], monitoring_time_in_minutes: 0)

    assert_equal config, D::DeployOptions.new(rollback_configuration: config).rollback_configuration
  end
end
