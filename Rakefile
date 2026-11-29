# frozen_string_literal: true

require 'yard'

desc "Run pre-flight verification test suite"
task :test do
  sh "bundle exec ruby verify.rb"
end

namespace :docs do
  desc "Generate HTML API documentation site using YARD"
  task :build do
    sh "bundle exec yard doc"
    puts "\n== Documentation generated in doc/index.html =="
  end

  desc "Start live documentation server (http://localhost:8808)"
  task :serve do
    sh "bundle exec yard server --reload"
  end
end

desc "Default task: verify tests and build documentation"
task default: [:test]
