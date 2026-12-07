require "rails_helper"

# config/initializers/dev_hosts.rb: development refuses to start when thin.ly's
# own address is also one of LevelCode's, which sent every thin.ly page on the
# tunnel to /ai.
RSpec.describe "Development host check" do
  let(:initializer) { Rails.root.join("config/initializers/dev_hosts.rb") }

  def boot(dev_host:, levelcode_hosts:)
    allow(Rails.env).to receive(:development?).and_return(true)
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:[]).with("DEV_HOST").and_return(dev_host)
    allow(ENV).to receive(:fetch).with("LEVELCODE_HOSTS", anything).and_return(levelcode_hosts)
    load initializer
  end

  it "refuses to start when thin.ly's address is listed as LevelCode's" do
    expect { boot(dev_host: "https://thinly.ngrok.app", levelcode_hosts: "levelcode.ai,www.levelcode.ai,thinly.ngrok.app") }
      .to raise_error(RuntimeError, /DEV_HOST \(thinly\.ngrok\.app\) is also listed in LEVELCODE_HOSTS/)
  end

  it "spells out the settings, keeping /ai on thin.ly's address with a single tunnel" do
    expect { boot(dev_host: "https://thinly.ngrok.app", levelcode_hosts: "thinly.ngrok.app") }
      .to raise_error(RuntimeError) { |error|
        expect(error.message).to include(%(LEVELCODE_ORIGIN: "https://<LevelCode's tunnel host>"))
        expect(error.message).to include(%(LEVELCODE_ORIGIN: "https://thinly.ngrok.app"))
      }
  end

  it "starts when each product has an address of its own" do
    expect { boot(dev_host: "https://thinly.ngrok.app", levelcode_hosts: "levelcode.ai,levelcode-dev.ngrok.app") }
      .not_to raise_error
  end

  it "ignores the case of a host" do
    expect { boot(dev_host: "https://Thinly.Ngrok.App", levelcode_hosts: "THINLY.ngrok.app") }.to raise_error(RuntimeError)
  end
end
