require "rails_helper"
require "shellwords"

# CREATOR_PAGES.md phase 1, "done when": a phone photo comes back upright as
# small WebP sizes with a blur placeholder, and no stored file keeps the GPS
# position the phone wrote into it.
RSpec.describe MediaPipeline do
  let(:dir) { Pathname(Dir.mktmpdir("pipeline-spec")) }
  let(:storage) { MediaStorage::Local.new(dir.join("store")) }
  let(:user) { create(:user) }

  before do
    skip "ImageMagick is not installed" unless PhotoFixtures.imagemagick?
    MediaStorage.backend = storage
  end

  after do
    MediaStorage.backend = nil
    MediaModeration.current = nil
    FileUtils.rm_rf(dir)
  end

  def upload(path, content_type)
    asset = MediaAsset.create!(user: user, content_type: content_type, byte_size: File.size(path), status: "uploaded")
    storage.write(asset.upload_key, File.binread(path))
    asset
  end

  def stored_files(asset)
    asset.variants.values.map { |variant| storage.path_for(variant["key"]) }
  end

  # The chunks of a WebP's RIFF container: "VP8 ", "VP8L", "VP8X", "ALPH",
  # "ICCP", and "EXIF" or "XMP " when it carries metadata.
  def webp_chunks(path)
    bytes = File.binread(path)
    offset = 12
    chunks = []
    while offset + 8 <= bytes.bytesize
      chunks << bytes[offset, 4]
      size = bytes[offset + 4, 4].unpack1("V")
      offset += 8 + size + (size % 2)
    end
    chunks
  end

  describe "a phone photo turned sideways, with a GPS position" do
    # The seed goes before plasma:fractal, or it seeds nothing and the photo is
    # different every run.
    let(:photo) do
      path = PhotoFixtures.make(dir.join("phone.jpg"), "-seed", "3", "-size", "3000x2000", "plasma:fractal")
      PhotoFixtures.with_exif(path, orientation: 6, gps: [ 48.8584, 2.2945 ])
    end

    it "makes upright WebP sizes, a grid tile, a placeholder and a colour" do
      expect(PhotoFixtures.exif(photo)).to include("GPSLatitude")

      asset = described_class.new(upload(photo, "image/jpeg")).call

      expect(asset.status).to eq("ready")
      # Orientation 6 means "rotate a quarter turn": 3000x2000 shows as 2000x3000,
      # and the master is capped at 2560 on its longest edge.
      expect([ asset.width, asset.height ]).to eq([ 1707, 2560 ])
      expect(asset.variants.keys).to match_array(%w[master w320 w640 w1080 w1440 grid])
      expect(asset.variants["w1080"]).to include("width" => 1080, "height" => 1620)
      expect(asset.variants["grid"]).to include("width" => 640, "height" => 800)
      expect(asset.placeholder).to start_with("data:image/webp;base64,")
      expect(asset.placeholder.bytesize).to be < 1_000
      expect(asset.dominant_color).to match(/\A#\h{6}\z/)
    end

    it "keeps no location (or any EXIF) in any stored file, and deletes the original" do
      asset = described_class.new(upload(photo, "image/jpeg")).call

      files = stored_files(asset)
      expect(files.size).to eq(6)
      files.each do |file|
        expect(PhotoFixtures.exif(file)).to eq(""), "#{file.basename} still has EXIF"
        # Where a WebP keeps metadata. (Searching the bytes for "GPS" matched
        # compressed image data about 1 run in 7.)
        expect(webp_chunks(file)).not_to include("EXIF", "XMP "), "#{file.basename} still carries metadata"
      end
      expect(storage.head(asset.upload_key)).to be_nil
    end

    it "measures every size as it really is" do
      asset = described_class.new(upload(photo, "image/jpeg")).call

      asset.variants.each_value do |variant|
        size = `magick identify -format "%w %h" #{Shellwords.escape(storage.path_for(variant['key']).to_s)}`
        expect(size).to eq("#{variant['width']} #{variant['height']}")
        expect(variant["bytes"]).to eq(File.size(storage.path_for(variant["key"])))
      end
    end
  end

  it "brings a 12-megapixel photo's 1080 px size under 150 KB" do
    photo = PhotoFixtures.make(dir.join("big.jpg"), "-seed", "11", "-size", "4032x3024", "plasma:fractal", "-quality", "92")

    asset = described_class.new(upload(photo, "image/jpeg")).call

    expect(asset.status).to eq("ready")
    expect(asset.variants["w1080"]["bytes"]).to be <= 150.kilobytes
  end

  it "never makes a size wider than the photo, except the smallest" do
    photo = PhotoFixtures.make(dir.join("tiny.png"), "-size", "200x150", "gradient:white-black")

    asset = described_class.new(upload(photo, "image/png")).call

    expect(asset.variants.keys).to match_array(%w[master w320 grid])
    expect(asset.variants["w320"]["width"]).to eq(200)
  end

  it "keeps transparency in a PNG" do
    photo = PhotoFixtures.make(dir.join("alpha.png"), "-size", "800x600", "xc:none", "-fill", "red", "-draw", "circle 400,300 400,100")

    asset = described_class.new(upload(photo, "image/png")).call

    expect(asset.status).to eq("ready")
    opaque = `magick #{Shellwords.escape(storage.path_for(asset.variants['w640']['key']).to_s)} -format "%[opaque]" info:`
    expect(opaque).to eq("False")
  end

  it "takes only the first frame of an animated GIF" do
    photo = PhotoFixtures.make(dir.join("anim.gif"), "-size", "300x300", "xc:red", "xc:blue", "xc:green")

    asset = described_class.new(upload(photo, "image/gif")).call

    expect(asset.status).to eq("ready")
    frames = `magick identify #{Shellwords.escape(storage.path_for(asset.variants['w320']['key']).to_s)}`.lines.size
    expect(frames).to eq(1)
  end

  it "reads HEIC, the iPhone's own format" do
    skip "this ImageMagick can't write HEIC" unless `magick -list format`.match?(/HEIC\s+\S+\s+rw/)
    photo = PhotoFixtures.make(dir.join("iphone.heic"), "-size", "1200x900", "plasma:fractal")

    asset = described_class.new(upload(photo, "image/heic")).call

    expect(asset.status).to eq("ready")
    expect(asset.width).to eq(1200)
  end

  it "fails a file that isn't a photo, in words, and deletes it" do
    path = dir.join("notes.jpg")
    File.write(path, "this is not a photo at all")
    asset = upload(path, "image/jpeg")

    described_class.new(asset).call

    expect(asset.reload.status).to eq("failed")
    expect(asset.error).to include("isn't a photo we can read")
    expect(storage.head(asset.upload_key)).to be_nil
  end

  it "fails a photo larger than the safety limits instead of eating the worker" do
    photo = PhotoFixtures.make(dir.join("wide.png"), "-size", "17000x8", "xc:white")

    asset = described_class.new(upload(photo, "image/png")).call

    expect(asset.status).to eq("failed")
    expect(asset.error).to include("couldn't process this photo")
  end

  it "holds a photo moderation wants a person to see first" do
    MediaModeration.current = Class.new { def check(_path) = :hold }.new
    photo = PhotoFixtures.make(dir.join("held.jpg"), "-size", "640x480", "xc:gray")

    asset = described_class.new(upload(photo, "image/jpeg")).call

    expect(asset.status).to eq("held")
    expect(asset.api_json[:urls]).to eq({})
  end

  it "puts private photos under the private prefix" do
    photo = PhotoFixtures.make(dir.join("members.jpg"), "-size", "640x480", "xc:gray")
    asset = upload(photo, "image/jpeg")
    asset.update!(visibility: "private")

    described_class.new(asset).call

    expect(asset.variants.values.map { |variant| variant["key"] }).to all(start_with("media/private/"))
    expect(asset.url("w320")).to include("?sig=")
  end

  it "cuts the grid tile around the focal point" do
    photo = PhotoFixtures.make(dir.join("wide-scene.png"), "-size", "1600x800", "xc:white", "-fill", "black", "-draw", "rectangle 1400,0 1600,800")
    asset = upload(photo, "image/png")
    asset.update!(crop: { "focal_x" => 1.0, "focal_y" => 0.5 })

    described_class.new(asset).call

    tile = storage.path_for(asset.variants["grid"]["key"]).to_s
    right_edge = `magick #{Shellwords.escape(tile)} -crop 10x800+630+0 -format "%[fx:mean]" info:`.to_f
    expect(right_edge).to be < 0.1 # the black band on the right made it into the tile
  end
end
