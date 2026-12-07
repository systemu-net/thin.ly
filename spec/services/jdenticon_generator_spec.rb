require "rails_helper"

RSpec.describe JdenticonGenerator do
  def png_for(identifier) = File.binread(described_class.new(identifier).generate.tempfile.path)

  # The PNG's chunk types, in order.
  def chunk_types(png)
    types = []
    position = 8
    while position < png.bytesize
      length = png.byteslice(position, 4).unpack1("N")
      types << png.byteslice(position + 4, 4)
      position += 12 + length
    end
    types
  end

  it "writes no time into the file, so the same identifier always gives the same bytes" do
    png = png_for("maria@example.com")

    expect(chunk_types(png)).to include("IHDR", "IDAT", "IEND")
    expect(chunk_types(png)).not_to include("tIME", "tEXt")
    expect(png_for("maria@example.com")).to eq(png)
  end
end
