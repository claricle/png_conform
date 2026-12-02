# frozen_string_literal: true

RSpec.describe "Psych usage in png_conform" do
  it "uses the yeptris adapter for LutaML YAML" do
    expect(Lutaml::Model::Config.yaml_adapter_type).to eq(:yeptris)
  end

  it "does not require yaml or psych or reference stdlib Psych in lib" do
    root = File.expand_path("../..", __dir__)
    forbidden = /\brequire\s*\(?\s*["'](?:yaml|psych)["']|(?<![\w:])(?:::)?Psych\b/
    offenders = Dir.glob("lib/**/*.rb", base: root).flat_map do |path|
      File.readlines(File.join(root, path)).filter_map.with_index(1) do |line, number|
        "#{path}:#{number}" if line.sub(/#.*/, "").match?(forbidden)
      end
    end

    expect(offenders).to be_empty
  end
end
