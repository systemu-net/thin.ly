require "rails_helper"

RSpec.describe StripeSplit::CardMap do
  def load(text)
    file = Tempfile.new([ "card_map", ".csv" ])
    file.write(text)
    file.close
    described_class.load(file.path)
  ensure
    file&.unlink
  end

  it "maps customers and cards from Stripe's file" do
    map = load(<<~CSV)
      customer_id_old,customer_id_new,payment_method_id_old,payment_method_id_new
      cus_1,cus_1,pm_old_1,pm_new_1
      cus_2,cus_2b,pm_old_2,pm_new_2
    CSV

    expect(map.customer("cus_2")).to eq("cus_2b")
    expect(map.card("pm_old_1")).to eq("pm_new_1")
    expect(map.cards_count).to eq(2)
  end

  it "keeps a customer's id when the file doesn't name it, as Stripe's copy does" do
    map = load("customer_id_old,customer_id_new,payment_method_id_old,payment_method_id_new\ncus_1,cus_1,pm_1,pm_2\n")
    expect(map.customer("cus_9")).to eq("cus_9")
  end

  it "has no new card for one the file doesn't name" do
    map = load("customer_id_old,customer_id_new,payment_method_id_old,payment_method_id_new\ncus_1,cus_1,pm_1,pm_2\n")
    expect(map.card("pm_unknown")).to be_nil
    expect(map.card(nil)).to be_nil
  end

  it "finds the columns by what they say, whatever their exact names" do
    map = load("Old Customer ID,New Customer ID,Old Card ID,New Card ID\n\"cus_a\",cus_b,card_x,pm_y\n")
    expect(map.customer("cus_a")).to eq("cus_b")
    expect(map.card("card_x")).to eq("pm_y")
  end

  it "reads a second copy's file alongside the first" do
    first = Tempfile.new([ "first", ".csv" ]).tap { |f| f.write("customer_id_old,customer_id_new,payment_method_id_old,payment_method_id_new\ncus_1,cus_1,pm_1,pm_1b\n") && f.close }
    second = Tempfile.new([ "second", ".csv" ]).tap { |f| f.write("customer_id_old,customer_id_new,payment_method_id_old,payment_method_id_new\ncus_2,cus_2,pm_2,pm_2b\n") && f.close }

    map = described_class.load("#{first.path}, #{second.path}")

    expect(map.card("pm_1")).to eq("pm_1b")
    expect(map.card("pm_2")).to eq("pm_2b")
  ensure
    [ first, second ].compact.each(&:unlink)
  end

  it "says so when there is no file" do
    expect { described_class.load(nil) }.to raise_error(StripeSplit::Error, /CARD_MAP/)
    expect { described_class.load("/nonexistent/map.csv") }.to raise_error(StripeSplit::Error, /No mapping file/)
  end
end
