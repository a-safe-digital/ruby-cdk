# frozen_string_literal: true

# Thresholds that the test suite and the Rakefile share.
module Tools
  # Percent of lines under lib/ and exe/ that the tests must execute.
  # Every line is executed or marked `# simplecov:disable` with a reason beside it.
  COVERAGE_LINE_FLOOR = 100
end
