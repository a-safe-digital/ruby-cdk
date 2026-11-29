# frozen_string_literal: true

# The code of the integration scenario's function: the file that the asset zips
# and Lambda runs, and the only file in its directory.
#
# One handler, `app.handler`, that answers the same hash whatever arrives, so
# there is no SDK, no gem and nothing to vendor: this file is the whole
# deployment package, in the shape of examples/lambda/lambda/app.rb. Nothing
# invokes the function; the scenario is about how its code reaches Lambda.
def handler(event:, context:)
  { "statusCode" => 200, "body" => "hello from the integration scenario" }
end
