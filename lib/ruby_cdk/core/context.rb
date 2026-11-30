# frozen_string_literal: true

require "json"
require_relative "../errors"

module RubyCdk
  # The context cache beside the app file (decision D-022). A lookup of an
  # existing resource is a command, never a side effect of synth:
  # `ruby-cdk lookup` calls AWS and writes its answers into
  # `cdk.context.json` in the app file's directory, and synthesis reads that
  # file and nothing else. The file is committed, so two machines read the
  # same answers and synthesize the same template.
  #
  # The file is one JSON object whose keys are queries and whose values are
  # answers. A key names the provider, the environment the answer is valid
  # for, and the query's arguments, so a second synthesis with the same props
  # hits it and an entry cannot be read for the wrong account or region (a
  # wrong-environment hit is worse than a miss). The values carry no
  # timestamp and nothing machine-derived: nothing in the file varies between
  # machines, and nothing in it enters a template verbatim but what AWS
  # answered.
  #
  # This module owns the file and the keys. The answers' shapes belong to the
  # provider that wrote them and the construct that reads them; today there
  # is one, the VPC (EC2::Vpc.from_lookup reads it, Deploy::Sdk::Ec2Client
  # writes it).
  module Context
    # The CDK's file name, beside the app file (App.build! computes the path).
    FILE_NAME = "cdk.context.json"

    # One lookup query: the provider, the environment the answer must be
    # valid for, and the arguments as flat String pairs (for the VPC:
    # "vpc-id" => ..., one "tag.<Name>" => <value> per tag). The arguments
    # are concrete by construction: the construct that builds a Query has
    # already refused tokens.
    Query = Data.define(:provider, :account, :region, :args) do
      # The key the answer is cached under.
      def key
        Context.key(self)
      end

      # The query as a person reads it in a refusal: "tag.Name=main, vpc-id=vpc-0abc".
      def describe
        args.keys.sort.map { |name| "#{name}=#{args[name]}" }.join(", ")
      end
    end

    # Exit 1. The cache has no answer for a query the app makes: synthesis
    # stops with the command that answers it. The lookup command catches the
    # class, answers the query, writes the cache and synthesizes again.
    class Miss < PreconditionError
      attr_reader :query, :path, :where

      # The key the missed answer is cached under, as the lookup command
      # names it.
      def key
        query.key
      end

      # where names the construct that asked, as "the Vpc \"Net\" of the
      # stack \"blog\""; nil when the caller has no better words.
      def initialize(query:, path:, where: nil)
        @query = query
        @path = path
        @where = where || "a construct of this app"
        detail = query.describe.empty? ? "without further arguments" : "(#{query.describe})"
        super("This app reads context that is not cached yet: #{where} makes a #{query.provider} lookup " \
          "#{detail} for account #{query.account} in #{query.region}, and #{path} holds no answer for it. " \
          "Nothing was synthesized.\n" \
          "Run `ruby-cdk lookup`, then run the command again. The lookup calls AWS and writes the answer into " \
          "#{path}, which is committed, so two machines synthesize the same template.")
      end
    end

    class << self
      # The key one answer is cached under: "provider:account=...:region=...:arg=...",
      # the arguments sorted, a colon in a name or value quoted as the CDK
      # quotes its own keys (context-provider.ts, colonQuote). The same query
      # always gives the same key, so a repeated synthesis hits.
      def key(query)
        props = [ "account=#{query.account}", "region=#{query.region}" ]
        query.args.each { |name, value| props << "#{quote(name)}=#{quote(value)}" }
        "#{query.provider}:#{props.sort.join(":")}"
      end

      # The answer cached for a query, or Miss. An entry whose payload names
      # another environment than its key does is refused, not read: the key
      # and the entry disagreeing means the file was edited by hand.
      def answer(path, query, where: nil)
        entry = read(path)[query.key]
        raise Miss.new(query: query, path: path, where: where) unless entry

        unless entry["region"] == query.region && entry["owner_account_id"] == query.account
          raise PreconditionError, "The cache #{path} answers #{query.key} with an entry for account " \
            "#{entry["owner_account_id"].inspect} in region #{entry["region"].inspect}, but this app asks for " \
            "account #{query.account} in region #{query.region}. The key and the entry disagree, so the file was " \
            "edited by hand: correct it or remove the entry, then run `ruby-cdk lookup` again."
        end

        entry
      end

      # Every entry of a cache file, {} when there is none yet. A file that
      # is not an object of objects is refused, not silently ignored.
      def read(path)
        return {} unless File.file?(path)

        entries = JSON.parse(File.read(path))
        unless entries.is_a?(Hash) && entries.keys.all?(String) && entries.values.all?(Hash)
          raise PreconditionError, "#{path} is not a context cache this tool wrote: the top level must be a " \
            "JSON object whose values are objects. Correct it by hand or remove it, then run `ruby-cdk lookup` again."
        end

        entries
      rescue JSON::ParserError => e
        raise PreconditionError, "#{path} is not valid JSON (#{e.message}), so it cannot be read as a context " \
          "cache. Correct it by hand or remove it, then run `ruby-cdk lookup` again."
      end

      # Writes the entries in place. The keys are sorted, so the bytes do not
      # depend on the order the queries were answered in, and two machines
      # with the same answers hold the same file. Values are written as the
      # provider shaped them: strings, arrays and objects, no timestamps.
      def write(path, entries)
        File.write(path, "#{JSON.pretty_generate(entries.sort.to_h)}\n")
        path
      end

      private

      # context-provider.ts, colonQuote: `$` doubles, `:` becomes `$:`, so
      # that the key splits back on its own colons.
      def quote(text)
        text.to_s.gsub("$", "$$").gsub(":", "$:")
      end
    end
  end
end
