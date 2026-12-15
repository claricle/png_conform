# frozen_string_literal: true

require_relative "../../script/coverage_matrix"

RSpec.describe "Static chunk coverage matrix" do
  subject(:generator) { PngConform::CoverageMatrix.new }

  let(:matrix) { generator.build }
  let(:rows) { matrix.fetch("chunks") }

  it "keeps both committed artifacts current" do
    generator.render.each do |name, content|
      path = File.join(PngConform::CoverageMatrix::ROOT, "docs/coverage", name)
      expect(File.read(path)).to eq(content),
                                 "#{name} is stale; run bundle exec rake coverage:matrix"
    end
  end

  it "includes all registered validators and available profiles" do
    expect(rows.size).to eq(47)
    expect(rows.map { |row| row.fetch("chunk") }).to eq(
      PngConform::Validators::ChunkRegistry::VALIDATOR_PATHS.keys.sort,
    )
    expect(matrix.fetch("profiles")).to eq(
      PngConform::Services::ProfileManager.available_profiles.map(&:to_s).sort,
    )
    expect(rows.count { |row| (row.fetch("subformats") & %w[PNG APNG]).any? }).to eq(28)
    expect(rows.count { |row| (row.fetch("subformats") & %w[MNG JNG]).any? }).to eq(19)
  end

  it "reports the four profile statuses" do
    web = rows.to_h { |row| [row.fetch("chunk"), row.fetch("profiles").fetch("web")] }
    expect(web.slice("IHDR", "tEXt", "iCCP", "acTL")).to eq(
      "IHDR" => "required", "tEXt" => "optional",
      "iCCP" => "prohibited", "acTL" => "undefined"
    )
  end

  it "changes both artifacts when profile policy changes" do
    manager = PngConform::Services::ProfileManager
    profile = manager.get_profile(:web).merge(required_chunks: %w[IHDR IDAT IEND acTL])
    original = generator.render
    allow(manager).to receive(:get_profile).and_call_original
    allow(manager).to receive(:get_profile).with(:web).and_return(profile)
    generator.render.each { |name, content| expect(content).not_to eq(original.fetch(name)) }
  end

  it "changes both artifacts when a registry entry changes" do
    registry = PngConform::Validators::ChunkRegistry
    original = generator.render
    stub_const("PngConform::Validators::ChunkRegistry::VALIDATOR_PATHS",
               registry::VALIDATOR_PATHS.except("iDOT"))
    generator.render.each { |name, content| expect(content).not_to eq(original.fetch(name)) }
  end

  it "counts requirement IDs once regardless of emitter site count" do
    emitter = PngConform::Diagnostics::Catalog::Emitter.new(
      file: "validators/critical/ihdr_validator.rb", call: "validate", sites: 3,
    )
    requirement = PngConform::Diagnostics::Catalog::Requirement.new(
      id: "png.IHDR.test", emitters: [emitter, emitter],
    )
    inventory = instance_double(PngConform::Diagnostics::Catalog, requirements: [requirement])
    allow(PngConform::Diagnostics::Catalog).to receive(:default).and_return(inventory)
    ihdr = rows.find { |row| row.fetch("chunk") == "IHDR" }
    expect(ihdr.fetch("requirement_count")).to eq(1)
  end

  it "honors wildcard optional policy after required and prohibited entries" do
    manager = PngConform::Services::ProfileManager
    profile = manager.get_profile(:web).merge(optional_chunks: ["*"])
    allow(manager).to receive(:get_profile).and_call_original
    allow(manager).to receive(:get_profile).with(:web).and_return(profile)
    web = rows.to_h { |row| [row.fetch("chunk"), row.fetch("profiles").fetch("web")] }
    expect(web.slice("IHDR", "iCCP", "acTL")).to eq(
      "IHDR" => "required", "iCCP" => "prohibited", "acTL" => "optional",
    )
  end
end
