# frozen_string_literal: true

source "https://rubygems.org"

git_source(:github) { |repo_name| "https://github.com/#{repo_name}" }

# Specify your gem's dependencies in job-iteration.gemspec
gemspec

# for integration testing
gem "sidekiq", ">= 8.0.9" # Fixes incompatibility with connection_pool >= 3.0.0
gem "resque", ">= 3.0.0"
gem "delayed_job"
gem "connection_pool", ">= 3.0.0"

if defined?(@rails_gems_requirements) && @rails_gems_requirements
  # We avoid the `gem "..."` syntax here so Dependabot doesn't try to update these gems.
  [
    "activejob",
    "activerecord",
    "railties",
  ].each { |name| gem name, @rails_gems_requirements }
else
  # gem "activejob" # Set in gemspec
  gem "activerecord"
  gem "railties"
end

gem "mysql2", github: "brianmario/mysql2"
gem "globalid"
gem "i18n"
gem "redis"

gem "pry"
gem "mocha"

gem "rubocop-shopify", require: false
gem "yard"
gem "rake"
gem "csv" # required for Ruby 3.4+
gem "mutex_m" # Required for Ruby 3.4+
gem "json", ">= 3"

# for unit testing optional sorbet support
gem "sorbet-runtime", ">= 0.6.12698"
if Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("3.3")
  gem "tapioca", ">= 0.20"
else
  gem "tapioca", ">= 0.19.1", "< 0.20" # Fixes incompatibility with Sorbet >= 0.6.13149 (has_rest removal)
end

gem "logger"
