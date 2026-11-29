# frozen_string_literal: true

require "json"

# The code of the function: the file that the asset zips and Lambda runs.
#
# One handler, `app.handler`, behind two triggers. API Gateway hands it the
# HTTP request as a proxy event and takes a response back; EventBridge calls
# it on the schedule with a "Scheduled Event", which carries the source
# aws.events. The handler tells one from the other by that source. What it
# answers is made of the request alone: nothing of the environment - the
# DB_PASSWORD the stack hands it included - goes into a response or a log.
#
# There is no SDK, no gem and nothing to vendor here - this file is the whole
# deployment package. The role is granted the queue, the topic and the
# parameter, and the environment names them; this handler does not call them,
# because the AWS SDK for Ruby is not part of Lambda's runtime and a function
# that calls AWS vendors it into its package.
def handler(event:, context:)
  if event["source"] == "aws.events"
    warn "scheduled event #{event["id"]} at #{event["time"]}"
    return
  end

  {
    "statusCode" => 200,
    "headers" => { "content-type" => "application/json" },
    "body" => JSON.generate(
      "requestId" => event.dig("requestContext", "requestId"),
      "method" => event["httpMethod"],
      "path" => event["path"]
    )
  }
end
