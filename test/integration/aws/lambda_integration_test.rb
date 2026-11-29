# frozen_string_literal: true

# The hotswap scenario over real CloudFormation (test/integration/aws/lambda.rb):
# bootstrapped, created through a change set with its asset uploaded, updated by
# --hotswap, left as it was by --hotswap when a change is refused, updated by
# --hotswap-fallback, destroyed, and the audit that shows nothing left. Run by
# `rake integration` only, under the three variables of WF-5.

require_relative "../runner"
require_relative "lambda"

class LambdaIntegrationTest < Minitest::Test
  def test_lambda_is_hotswapped_and_destroys_clean
    Integration::Aws.lambda_hotswap
  end
end
