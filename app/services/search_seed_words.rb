require "digest"

class SearchSeedWords
  attr_reader :sources

  def initialize
    @reviewed = {}
    @sources = [reviewed_source("en", "reviewed", "config/search_seed_common_words.txt")]
    %w[es id pt].each do |language|
      @sources << reviewed_source(language, "reviewed-#{language}", "config/search_seed_common_words/#{language}.txt")
    end

    directory = Rails.root.join("config/search_seed_dictionary")
    source = JSON.parse(File.read(directory.join("source.json")))
    dictionary_path = directory.join(source.fetch("file"))
    raise "Dictionary checksum differs from source metadata" unless Digest::SHA256.file(dictionary_path).hexdigest == source.fetch("sha256")

    @dictionary = File.readlines(dictionary_path, chomp: true).to_set
    source["copyright_notice"] = File.read(directory.join(source.fetch("copyright")))
    @sources << source
  end

  def reviewed_source(language, id, file)
    path = Rails.root.join(file)
    evidence = { source: id, kind: "reviewed_list", language: language }
    path.read.split.uniq.each { |word| (@reviewed[word] ||= []) << evidence }
    { "id" => id, "kind" => "reviewed_list", "language" => language,
      "file" => file, "sha256" => Digest::SHA256.file(path).hexdigest }
  end

  def evidence(value)
    matches = @reviewed[value]&.dup || []
    matches << { source: "esdb", kind: "dictionary", language: "en" } if @dictionary.include?(value)
    matches
  end
end
