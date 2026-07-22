# frozen_string_literal: true

RSpec.describe PersonalizedFeed::PageController do
  fab!(:user)

  describe "#index" do
    context "when the user is anonymous" do
      it "does not expose the page" do
        get "/personalized"

        expect(response.status).to eq(404)
      end
    end

    context "when the user is signed in" do
      before { sign_in(user) }

      it "renders the application shell for direct navigation" do
        get "/personalized"

        expect(response.status).to eq(200)
        expect(response.media_type).to eq("text/html")
        expect(response.body).to include("<section id='main'>")
      end
    end
  end
end
