# In development, thin.ly and LevelCode Cloud each need an address of their own.
#
# The app tells the two apart only by host (Levelcode::Hosts): a host listed in
# LEVELCODE_HOSTS serves LevelCode and sends every other path to /ai. When
# thin.ly's own address (DEV_HOST) is on that list too, every thin.ly page and
# email link on it lands on LevelCode instead (/links became /ai/links). So
# development refuses to start until LevelCode has its own address.
if Rails.env.development?
  thinly_url = ENV["DEV_HOST"].to_s
  thinly_host = (URI.parse(thinly_url).host.to_s.downcase rescue "")
  levelcode_hosts = ENV.fetch("LEVELCODE_HOSTS", "levelcode.ai,www.levelcode.ai").split(",").map { |host| host.strip.downcase }

  if thinly_host.present? && levelcode_hosts.include?(thinly_host)
    raise <<~MESSAGE
      DEV_HOST (#{thinly_host}) is also listed in LEVELCODE_HOSTS, so every thin.ly page and
      email link on it would be sent to LevelCode (/ai).

      Give LevelCode an address of its own, such as a second tunnel, and set both settings
      under development: in config/application.yml:

        development:
          LEVELCODE_HOSTS: "levelcode.ai,www.levelcode.ai,<LevelCode's tunnel host>"
          LEVELCODE_ORIGIN: "https://<LevelCode's tunnel host>"

      With a single tunnel, keep LevelCode at /ai on #{thinly_host} instead. LEVELCODE_ORIGIN
      must then be thin.ly's address too; left unset, it sends /ai to levelcode.ai:

        development:
          LEVELCODE_HOSTS: "levelcode.ai,www.levelcode.ai"
          LEVELCODE_ORIGIN: "#{thinly_url}"

      Values exported in your shell win over config/application.yml, so unset
      LEVELCODE_HOSTS and LEVELCODE_ORIGIN there too. Then restart.
    MESSAGE
  end
end
