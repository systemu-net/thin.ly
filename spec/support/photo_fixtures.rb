require "shellwords"

# Real photo files for the media specs, made with ImageMagick at test time.
#
# `with_exif(jpeg, orientation:, gps:)` writes an EXIF block the way a phone
# does — an Orientation tag and a GPS position — so specs can prove the
# pipeline turns the photo upright and that no stored file keeps the location.
module PhotoFixtures
  module_function

  def imagemagick? = system("magick -version > /dev/null 2>&1")

  def make(path, *args)
    system("magick", *args, path.to_s, exception: true)
    path.to_s
  end

  def exif(path) = `magick identify -format "%[EXIF:*]" #{Shellwords.escape(path.to_s)}[0] 2>/dev/null`

  # Inserts an EXIF APP1 segment right after the JPEG's start marker.
  def with_exif(jpeg_path, orientation: 6, gps: [ 48.8584, 2.2945 ])
    bytes = File.binread(jpeg_path)
    raise ArgumentError, "not a JPEG" unless bytes.start_with?("\xFF\xD8".b)

    tiff = exif_tiff(orientation, gps)
    payload = "Exif\0\0".b + tiff
    segment = "\xFF\xE1".b + [ payload.bytesize + 2 ].pack("n") + payload
    File.binwrite(jpeg_path, bytes[0, 2] + segment + bytes[2..])
    jpeg_path.to_s
  end

  # Big-endian TIFF: IFD0 (Orientation, GPS pointer) at 8, GPS IFD at 38,
  # latitude rationals at 92, longitude at 116.
  def exif_tiff(orientation, gps)
    lat, lng = gps
    short = ->(tag, value) { [ tag, 3, 1, value, 0 ].pack("nnNnn") }
    long = ->(tag, value) { [ tag, 4, 1, value ].pack("nnNN") }
    ascii = ->(tag, text) { [ tag, 2, 2 ].pack("nnN") + text.ljust(4, "\0") }
    rational3 = ->(tag, offset) { [ tag, 5, 3, offset ].pack("nnNN") }
    dms = lambda do |value|
      degrees = value.abs.floor
      minutes = ((value.abs - degrees) * 60).floor
      seconds = (((value.abs - degrees) * 60 - minutes) * 60 * 100).round
      [ degrees, 1, minutes, 1, seconds, 100 ].pack("N6")
    end

    header = "MM".b + [ 42, 8 ].pack("nN")
    ifd0 = [ 2 ].pack("n") + short.(0x0112, orientation) + long.(0x8825, 38) + [ 0 ].pack("N")
    gps_ifd = [ 4 ].pack("n") +
              ascii.(0x0001, lat.negative? ? "S" : "N") + rational3.(0x0002, 92) +
              ascii.(0x0003, lng.negative? ? "W" : "E") + rational3.(0x0004, 116) +
              [ 0 ].pack("N")
    (header + ifd0 + gps_ifd + dms.(lat) + dms.(lng)).b
  end
end
