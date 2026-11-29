# ImageMagick reads files people upload (avatars, creator-page photos), so it
# runs with hard ceilings: a "decompression bomb" — a small file that claims
# to be enormous — fails fast instead of eating a worker. 128 megapixels is far
# above any phone camera; real photos never get near these.
MiniMagick.configure do |config|
  config.timeout = 60
  config.cli_env = {
    "MAGICK_AREA_LIMIT" => "128MP",
    "MAGICK_WIDTH_LIMIT" => "16384",
    "MAGICK_HEIGHT_LIMIT" => "16384",
    "MAGICK_MEMORY_LIMIT" => "512MiB",
    "MAGICK_MAP_LIMIT" => "1GiB",
    "MAGICK_DISK_LIMIT" => "2GiB",
    "MAGICK_TIME_LIMIT" => "60"
  }.freeze
end
