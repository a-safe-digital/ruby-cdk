# frozen_string_literal: true

require "rbconfig"
require "tmpdir"
require_relative "../tools/aws_isolation"

desc "Security rules over every example's template, with .ruby-cdk/nag.yml if there is one"
task :nag do
  # The examples are synthesized into a directory of this task's own, every
  # time it runs: what the gate checks is what the examples are now, never
  # whatever a cdk.out left behind by another run holds. No AWS, no
  # credentials, deterministic bytes. Until 2026-11-29 the task read cdk.out
  # and synthesized only when it held no template, so any template written
  # there since -- a sandbox app's, for one -- was checked in the examples'
  # place, and the examples were not checked at all.
  require_relative "../lib/ruby_cdk"
  Dir.mktmpdir("ruby-cdk-nag") do |out_dir|
    Dir["examples/*/cdk.rb"].sort.each { |app_file| RubyCdk::App.build!(app_file:, out_dir:) }
    RubyCdk::App.instances.each(&:synth)

    templates = Dir[File.join(out_dir, "*.template.json")].sort
    abort "nag: the examples produced no templates" if templates.empty?

    require_relative "../lib/ruby_cdk/nag"

    Tools::AwsIsolation.scrub!
    config = RubyCdk::Nag.load_config
    reports = RubyCdk::Nag.check_all(templates_by_stack(templates), config:)

    reports.each do |stack_name, report|
      puts "nag: #{stack_name}: #{report.violations.length} violation#{"s" if report.violations.length != 1}" \
        "#{", #{report.skipped.length} skipped" unless report.skipped.empty?}"
      report.violations.each do |violation|
        puts "  #{violation.severity} #{violation.rule} #{violation.logical_id}: #{violation.message}"
        puts "    at #{violation.path}" if violation.path && !violation.path.empty?
      end
      report.warnings.each { |warning| puts "  warning: #{warning.message}" }
    end

    failing = reports.select { |_name, report| report.fails?(config.threshold) }
    unless failing.empty?
      puts
      puts "nag: #{failing.length} stack#{"s" if failing.length > 1} fail the #{config.threshold} threshold. " \
        "Suppressions go in .ruby-cdk/nag.yml or in a resource's metadata, each with a reason."
    end
    raise RubyCdk::RulesFailed, "security rules failed" unless failing.empty?
  end
end

def templates_by_stack(paths)
  paths.to_h do |path|
    [ File.basename(path, ".template.json"), JSON.parse(File.read(path)) ]
  end
end
