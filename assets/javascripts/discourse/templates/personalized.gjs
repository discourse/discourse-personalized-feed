import { on } from "@ember/modifier";
import DNavigation from "discourse/components/d-navigation";
import Layout from "discourse/components/discovery/layout";
import Topics from "discourse/components/discovery/topics";
import bodyClass from "discourse/helpers/body-class";
import getURL from "discourse/lib/get-url";
import DButton from "discourse/ui-kit/d-button";
import DConditionalLoadingSpinner from "discourse/ui-kit/d-conditional-loading-spinner";
import DEmptyState from "discourse/ui-kit/d-empty-state";
import { i18n } from "discourse-i18n";

export default <template>
  {{bodyClass "personalized-feed-page"}}
  <Layout @model={{@controller.model}}>
    <:navigation>
      <section class="navigation-container">
        <DNavigation @model={{@controller.model}} @filterMode="personalized" />
        {{#if @controller.canTuneFeed}}
          <DButton
            @icon="wand-magic-sparkles"
            @label="personalized_feed.tune"
            @action={{@controller.tuneFeed}}
            class="btn-default personalized-feed-tune"
          />
        {{/if}}
      </section>
    </:navigation>
    <:list>
      {{#if @controller.personalizedFeedTracker.lastDismissed}}
        <div class="alert alert-info personalized-feed-undo" role="status">
          {{i18n "personalized_feed.dismissed"}}
          <DButton
            @label="personalized_feed.undo"
            @action={{@controller.undoDismiss}}
          />
        </div>
      {{/if}}
      {{#if @controller.hasTopics}}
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
      {{else}}
        <section
          class="personalized-feed-preparation"
          aria-busy={{if @controller.isPreparing "true" "false"}}
          role="status"
        >
          <DConditionalLoadingSpinner @condition={{@controller.isPreparing}} />
          <DEmptyState
            @body={{i18n @controller.preparationDescription}}
            @ctaHref={{getURL "/latest"}}
            @ctaLabel={{i18n "personalized_feed.browse_latest"}}
            @title={{i18n @controller.preparationTitle}}
          >
            <:tip>
              {{#if @controller.canRetryPreparation}}
                <DButton
                  class="btn-default personalized-feed-preparation__retry"
                  @action={{@controller.retryPreparation}}
                  @disabled={{@controller.retryingPreparation}}
                  @label="personalized_feed.retry_preparation"
                />
              {{/if}}
            </:tip>
          </DEmptyState>
        </section>
      {{/if}}
    </:list>
  </Layout>
</template>
