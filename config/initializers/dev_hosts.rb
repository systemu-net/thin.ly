# In development, thin.ly and LevelCode Cloud each need an address of their own.
#
# The app tells the two apart only by host (Levelcode::Hosts): a host listed in
# LEVELCODE_HOSTS serves LevelCode and sends every other path to /ai. When
# thin.ly's own address (DEV_HOST) is on that list too, every thin.ly page and
# email link on it lands on LevelCode instead (/links became /ai/links). So
# development refuses to start until LevelCode has its own address.
if Rails.env.development?
  thinly_host = (URI.parse(ENV["DEV_HOST"].to_s).host.to_s.downcase rescue "")
  levelcode_hosts = ENV.fetch("LEVELCODE_HOSTS", "levelcode.ai,www.levelcode.ai").split(",").map { |host| host.strip.downcase }

  if thinly_host.present? && levelcode_hosts.include?(thinly_host)
    raise <<~MESSAGE
      DEV_HOST (#{thinly_host}) is also listed in LEVELCODE_HOSTS, so every thin.ly page and
      email link on it would be sent to LevelCode (/ai).

      Give LevelCode an address of its own: point LEVELCODE_ORIGIN at LevelCode's own tunnel,
      list that host in LEVELCODE_HOSTS instead of #{thinly_host}, and restart.
      DEPLOY_CHECKLIST.md, "Development: two addresses", has the exact settings.

      Until that tunnel exists, removing #{thinly_host} from LEVELCODE_HOSTS is enough:
      LevelCode stays reachable at /ai on the same address.
    MESSAGE
  end
end
