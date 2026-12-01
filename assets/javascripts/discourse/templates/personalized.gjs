import { on } from "@ember/modifier";
import DNavigation from "discourse/components/d-navigation";
import DSegmentedControl from "discourse/components/d-segmented-control";
import Layout from "discourse/components/discovery/layout";
import Topics from "discourse/components/discovery/topics";
import DTooltip from "discourse/float-kit/components/d-tooltip";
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
      <section class="navigation-container personalized-feed-navigation">
        <DNavigation @model={{@controller.model}} @filterMode="personalized" />
        <div class="personalized-feed-controls">
          {{#if @controller.canChooseMethod}}
            <DSegmentedControl
              class="personalized-feed-method"
              @items={{@controller.recommendationMethods}}
              @label="personalized_feed.method.label"
              @name="personalized-feed-method"
              @onSelect={{@controller.selectMethod}}
              @size="small"
              @value={{@controller.recommendationMethod}}
              disabled={{@controller.switchingMethod}}
            />
            <DTooltip
              class="personalized-feed-method-help"
              @content={{i18n "personalized_feed.method.description"}}
              @icon="circle-info"
            >
              <:trigger>
                <DButton
                  class="btn-transparent personalized-feed-method-help__button"
                  @ariaLabel="personalized_feed.method.about"
                  @icon="circle-info"
                />
              </:trigger>
            </DTooltip>
          {{/if}}
          {{#if @controller.canTuneFeed}}
            <DButton
              class="btn-transparent personalized-feed-tune"
              @action={{@controller.tuneFeed}}
              @ariaLabel="personalized_feed.tune"
              @icon="sliders"
              @label="personalized_feed.tune_short"
              @title="personalized_feed.tune"
            />
          {{/if}}
        </div>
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
      {{#if @controller.fallbackNotice}}
        <div class="alert alert-info personalized-feed-fallback" role="status">
          <span class="personalized-feed-fallback__message">
            {{i18n @controller.fallbackNotice}}
          </span>
          {{#if @controller.recommendationsReady}}
            <DButton
              class="btn-primary personalized-feed-fallback__show"
              @action={{@controller.showRecommendations}}
              @label="personalized_feed.fallback.show"
            />
          {{else if @controller.canRetryPreparation}}
            <DButton
              class="btn-default personalized-feed-fallback__retry"
              @action={{@controller.retryPreparation}}
              @disabled={{@controller.retryingPreparation}}
              @label="personalized_feed.retry_preparation"
            />
          {{/if}}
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
