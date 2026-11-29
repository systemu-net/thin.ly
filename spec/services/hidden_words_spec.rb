require "rails_helper"

# How a creator's hidden words match (CREATOR_PAGES.md §11, phase 4).
RSpec.describe HiddenWords do
  let(:list) { [ "idiot", "free followers", "🍍", "ass", "café", "don't" ] }

  def held(text) = described_class.matches(text, list)

  it "ignores capitals and accents, and catches plurals" do
    expect(held("You IDIOT")).to eq([ "idiot" ])
    expect(held("idiots everywhere")).to eq([ "idiot" ])
    expect(held("ＩＤＩＯＴ")).to eq([ "idiot" ])
    expect(held("cafe")).to eq([ "café" ])
    expect(held("CAFÉ")).to eq([ "café" ])
    expect(held("don’t")).to eq([ "don't" ])
  end

  it "matches whole words only, so a word inside another is left alone" do
    expect(held("what an ass")).to eq([ "ass" ])
    expect(held("class act")).to be_empty
    expect(held("my assistant")).to be_empty
    expect(held("an idiotic take")).to be_empty
    expect(held("Hello @maria, good morning")).to be_empty
  end

  it "sees through digits for letters, spaced-out letters and stretched letters" do
    expect(held("1d10t")).to eq([ "idiot" ])
    expect(held("i.d.i.o.t")).to eq([ "idiot" ])
    expect(held("i d i o t")).to eq([ "idiot" ])
    expect(held("idiooooot")).to eq([ "idiot" ])
  end

  it "matches a phrase with any spaces or punctuation between its words, and emoji anywhere" do
    expect(held("get FREE-followers now")).to eq([ "free followers" ])
    expect(held("free   followers!!")).to eq([ "free followers" ])
    expect(held("followers free")).to be_empty
    expect(held("I love 🍍 pizza")).to eq([ "🍍" ])
    expect(held("pizza🍍🍍")).to eq([ "🍍" ])
  end

  it "keeps a tidy list: trimmed, one of each ignoring capitals and accents, in order, nothing broken" do
    expect(described_class.tidy([ "  Spam ", "spam", "", "SPÁM", "two  words", "\tfree\nfollowers", "\xFF".b ]))
      .to eq([ "Spam", "two words", "free followers" ])
  end

  it "has nothing to match without a list or a text" do
    expect(described_class.matches("anything", [])).to eq([])
    expect(described_class.matches("", list)).to eq([])
  end

  describe "the ready-made list of common offensive words" do
    it "holds abuse, however it's spelled" do
      [ "just kys", "k.y.s", "KILL YOURSELF", "kill urself", "fuck you", "f*ck you", "youre ugly", "you're ugly lol",
        "Send nudes pls", "i'll kill you", "1'll k1ll you" ].each do |text|
        expect(described_class.offensive?(text)).to be(true), "expected #{text.inspect} to be held"
      end
    end

    it "leaves everyday words alone, swearing as praise included" do
      [ "kill your darlings", "this is fucking great", "what a shot", "assessment day", "Scunthorpe united",
        "classic look", "new skills", "I love you", "you're beautiful", "the ugly duckling", "spicy food", "coonhound puppy" ].each do |text|
        expect(described_class.offensive?(text)).to be(false), "expected #{text.inspect} not to be held"
      end
    end

    it "is a tidy list where every entry catches itself" do
      words = described_class.offensive_words
      expect(words.size).to be > 100
      expect(described_class.tidy(words)).to eq(words)
      expect(words.reject { |word| described_class.offensive?(word) }).to be_empty
    end

    it "holds for a page only while its owner keeps it on" do
      profile = make_poster
      expect(described_class.check("just kys", profile)).to eq(words: [], offensive: true)
      profile.update!(hide_offensive_comments: false)
      expect(described_class.check("just kys", profile)).to eq(words: [], offensive: false)
    end
  end
end
