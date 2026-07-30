import DButton from "discourse/components/d-button";
import DNavigation from "discourse/components/d-navigation";
import Layout from "discourse/components/discovery/layout";
import Topics from "discourse/components/discovery/topics";
import bodyClass from "discourse/helpers/body-class";

export default <template>
  {{bodyClass "personalized-feed-page"}}
  <Layout @model={{@controller.model}}>
    <:navigation>
      <section class="navigation-container">
        <DNavigation @model={{@controller.model}} />
        <DButton
          @icon="wand-magic-sparkles"
          @label="personalized_feed.tune"
          @action={{@controller.tuneFeed}}
          class="btn-default personalized-feed-tune"
        />
      </section>
    </:navigation>
    <:list>
      <Topics
        @model={{@controller.model}}
        @canBulkSelect={{@controller.canBulkSelect}}
        @bulkSelectHelper={{@controller.bulkSelectHelper}}
      />
    </:list>
  </Layout>
</template>;
