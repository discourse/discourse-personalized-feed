import { on } from "@ember/modifier";
import DNavigation from "discourse/components/d-navigation";
import Layout from "discourse/components/discovery/layout";
import Topics from "discourse/components/discovery/topics";
import bodyClass from "discourse/helpers/body-class";
import DButton from "discourse/ui-kit/d-button";
import { i18n } from "discourse-i18n";

export default <template>
  {{bodyClass "personalized-feed-page"}}
  <Layout @model={{@controller.model}}>
    <:navigation>
      <section class="navigation-container">
        <DNavigation @model={{@controller.model}} @filterMode="personalized" />
        <DButton
          @icon="wand-magic-sparkles"
          @label="personalized_feed.tune"
          @action={{@controller.tuneFeed}}
          class="btn-default personalized-feed-tune"
        />
      </section>
    </:navigation>
    <:list>
      {{#if @controller.statusMessage}}
        <div class="personalized-feed-status" role="status">
          {{i18n @controller.statusMessage}}
        </div>
      {{/if}}
      {{#if @controller.personalizedFeedTracker.lastDismissed}}
        <div class="alert alert-info personalized-feed-undo" role="status">
          {{i18n "personalized_feed.dismissed"}}
          <DButton
            @label="personalized_feed.undo"
            @action={{@controller.undoDismiss}}
          />
        </div>
      {{/if}}
      {{! template-lint-disable no-invalid-interactive }}
      <div
        class="personalized-feed-list"
        {{on "click" @controller.trackTopicClick capture=true}}
        {{on "auxclick" @controller.trackTopicClick capture=true}}
      >
        <Topics
          @model={{@controller.model}}
          @canBulkSelect={{@controller.canBulkSelect}}
          @bulkSelectHelper={{@controller.bulkSelectHelper}}
        />
      </div>
    </:list>
  </Layout>
</template>
