# frozen_string_literal: true

require "webhookdb/tasks"
require "webhookdb/tasks/db"

RSpec.describe Webhookdb::Tasks::DB, :db do
  before(:all) do
    described_class.new
  end

  describe "revoke_public_connect" do
    let(:db) { Webhookdb::Postgres::Model.db }
    let(:dbname) { db.select(Sequel.function(:current_database)).single_value }

    def public_can_connect
      return db.fetch("SELECT has_database_privilege('public', ?, 'CONNECT') AS v", dbname).single_value
    end

    def current_user_can_connect
      return db.fetch("SELECT has_database_privilege(current_user, ?, 'CONNECT') AS v", dbname).single_value
    end

    after(:each) do
      # Restore the default so we don't leak this into other specs/processes sharing the test database.
      db << "GRANT CONNECT ON DATABASE #{dbname} TO PUBLIC"
      Rake::Task["db:revoke_public_connect"].reenable
    end

    it "revokes PUBLIC's CONNECT privilege and re-grants it to the current role" do
      expect(public_can_connect).to be(true)

      Rake::Task["db:revoke_public_connect"].invoke

      expect(public_can_connect).to be(false)
      expect(current_user_can_connect).to be(true)
    end
  end
end
