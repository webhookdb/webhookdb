# frozen_string_literal: true

RSpec.describe "Webhookdb::Customer::ResetCode", :db do
  let(:described_class) { Webhookdb::Customer::ResetCode }
  let(:customer) { Webhookdb::Fixtures.customer.create }
  let(:reset_code) { Webhookdb::Fixtures.reset_code(customer:).create }

  it "has a generated six-digit token" do
    expect(reset_code.token).to match(/^\d{6}$/)
  end

  it "expires after 15 minutes" do
    expect(reset_code.expire_at).to be_within(1.minute).of(15.minutes.from_now)
  end

  it "can be expired" do
    expect(reset_code).to be_usable
    expect(reset_code).to_not be_expired
    expect(reset_code).to_not be_used
    reset_code.expire!
    expect(reset_code.expire_at).to be_within(1.minute).of(Time.now)
    expect(reset_code).to_not be_usable
    expect(reset_code).to be_expired
    expect(reset_code).to_not be_used
  end

  describe "using" do
    it "sets expire_at to the time of use and marks the code as used" do
      expect(reset_code).to be_usable
      expect(reset_code).to_not be_expired
      expect(reset_code).to_not be_used
      reset_code.use!
      expect(reset_code.expire_at).to be_within(1.minute).of(Time.now)
      expect(reset_code).to_not be_usable
      expect(reset_code).to be_expired
      expect(reset_code).to be_used
    end

    it "marks any unused code on the customer as expired" do
      other_code = described_class.create(customer:, transport: "email")
      expect(other_code).to be_usable
      expect(other_code).to_not be_expired
      expect(other_code).to_not be_used

      reset_code.use!
      expect(other_code.refresh.expire_at).to be_within(1.minute).of(Time.now)
      expect(other_code).to_not be_usable
      expect(other_code).to be_expired
      expect(other_code).to_not be_used
    end
  end

  describe "datasets" do
    it "can select only usable codes" do
      used = Webhookdb::Fixtures.reset_code(customer:).create.use!
      expired = Webhookdb::Fixtures.reset_code(customer:).create(expire_at: 1.minute.ago)
      usable = Webhookdb::Fixtures.reset_code(customer:).create

      expect(described_class.usable).to contain_exactly(usable)
    end
  end

  describe "rate limiting" do
    after(:each) { delete_attempts(customer) }

    def delete_attempts(c)
      key = described_class._attempts_cache_key(c)
      Webhookdb::Redis.cache.with { |r| r.call("DEL", key) }
    end

    describe "check_rate_limit!" do
      it "does not raise for up to MAX_ATTEMPTS attempts" do
        expect do
          described_class::MAX_ATTEMPTS.times { described_class.check_rate_limit!(customer) }
        end.to_not raise_error
      end

      it "raises RateLimited, carrying the window in minutes, once more than MAX_ATTEMPTS attempts have been made" do
        described_class::MAX_ATTEMPTS.times { described_class.check_rate_limit!(customer) }
        expect { described_class.check_rate_limit!(customer) }.to raise_error(
          described_class::RateLimited, /15 minutes/,
        ) { |e| expect(e.retry_after_minutes).to eq(15) }
      end

      it "sets an expiration on the attempts counter matching MAX_ATTEMPTS_WINDOW" do
        described_class.check_rate_limit!(customer)
        key = described_class._attempts_cache_key(customer)
        ttl = Webhookdb::Redis.cache.with { |r| r.call("TTL", key) }
        expect(ttl).to be_within(5).of(described_class::MAX_ATTEMPTS_WINDOW.to_i)
      end

      it "tracks attempts separately per customer" do
        other_customer = Webhookdb::Fixtures.customer.create
        described_class::MAX_ATTEMPTS.times { described_class.check_rate_limit!(customer) }
        expect { described_class.check_rate_limit!(other_customer) }.to_not raise_error
      ensure
        delete_attempts(other_customer)
      end
    end

    describe "_reset_rate_limit" do
      it "clears the attempts counter so limited attempts can resume" do
        described_class::MAX_ATTEMPTS.times { described_class.check_rate_limit!(customer) }
        described_class._reset_rate_limit(customer)
        expect { described_class.check_rate_limit!(customer) }.to_not raise_error
      end
    end

    describe "use_code_with_token" do
      it "raises Unusable without incrementing past the limit if the token does not match a usable code" do
        expect do
          described_class.use_code_with_token(customer, "nope") {}
        end.to raise_error(described_class::Unusable)
      end

      it "raises Unusable if the code belongs to a different customer" do
        other_code = Webhookdb::Fixtures.reset_code.create
        expect do
          described_class.use_code_with_token(customer, other_code.token) {}
        end.to raise_error(described_class::Unusable)
      end

      it "yields and uses the code, then resets the attempts counter, on success" do
        # Use up all but one attempt; the call below should be the final allowed attempt.
        (described_class::MAX_ATTEMPTS - 1).times { described_class.check_rate_limit!(customer) }

        yielded = nil
        described_class.use_code_with_token(customer, reset_code.token) { |code| yielded = code }

        expect(yielded).to be === reset_code
        expect(reset_code.refresh).to be_used
        expect { described_class.check_rate_limit!(customer) }.to_not raise_error
      end

      it "raises RateLimited, instead of Unusable, once too many attempts have been made" do
        described_class::MAX_ATTEMPTS.times { described_class.check_rate_limit!(customer) }
        expect do
          described_class.use_code_with_token(customer, "nope") {}
        end.to raise_error(described_class::RateLimited)
      end
    end
  end
end
