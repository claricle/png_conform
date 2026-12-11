# frozen_string_literal: true

namespace :coverage do
  desc "Regenerate the static chunk coverage matrix"
  task :matrix do
    require_relative "../script/coverage_matrix"
    PngConform::CoverageMatrix.new.write
  end
end
