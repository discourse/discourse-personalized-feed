import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import { not, or } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import DConditionalLoadingSection from "discourse/ui-kit/d-conditional-loading-section";
import DModal from "discourse/ui-kit/d-modal";
import DToggleSwitch from "discourse/ui-kit/d-toggle-switch";
import { i18n } from "discourse-i18n";

export default class PersonalizedFeedPreferencesModal extends Component {
  @service personalizedFeedTracker;

  @tracked data;
  @tracked error;
  @tracked saving = false;

  constructor() {
    super(...arguments);
    this.load();
  }

  get recommendationsUnavailable() {
    return (
      this.data?.recommendation_method !== "collaborative" &&
      this.data?.embeddings_available === false
    );
  }

  async load() {
    try {
      this.data = await ajax("/personalized-feed/preferences.json");
    } catch {
      this.error = i18n("personalized_feed.error");
    }
  }

  @action
  async toggle() {
    this.error = null;
    this.saving = true;
    try {
      await ajax("/personalized-feed/opt-out", {
        type: "PUT",
        data: { disabled: !this.data.personalization_disabled },
      });
      await this.load();
    } catch {
      this.error = i18n("personalized_feed.error");
    } finally {
      this.saving = false;
    }
  }

  @action
  async toggleSeed(seed) {
    this.error = null;
    this.saving = true;
    try {
      await this.personalizedFeedTracker.feedback(
        seed.id,
        seed.excluded ? "restore_seed" : "exclude_seed",
        false
      );
      await this.load();
    } catch {
      this.error = i18n("personalized_feed.error");
    } finally {
      this.saving = false;
    }
  }

  <template>
    <DModal
      class="personalized-feed-preferences"
      @bodyClass="personalized-feed-preferences__body"
      @closeModal={{@closeModal}}
      @title={{i18n "personalized_feed.tune"}}
    >
      <:body>
        <p class="personalized-feed-preferences__intro">
          {{i18n "personalized_feed.explanation"}}
        </p>
        {{#if this.error}}<div
            class="alert alert-error"
            role="alert"
          >{{this.error}}</div>{{/if}}
        <DConditionalLoadingSection
          class="personalized-feed-preferences__content"
          @isLoading={{not (or this.data this.error)}}
        >
          {{#if this.data}}
            <div class="personalized-feed-preferences__setting">
              <div>
                <h2
                  class="personalized-feed-preferences__setting-title"
                  id="personalized-feed-setting-title"
                >
                  {{i18n "personalized_feed.personalize"}}
                </h2>
                <p
                  class="personalized-feed-preferences__description"
                  id="personalized-feed-setting-description"
                >
                  {{i18n "personalized_feed.personalize_description"}}
                </p>
              </div>
              <DToggleSwitch
                aria-describedby="personalized-feed-setting-description"
                aria-labelledby="personalized-feed-setting-title"
                disabled={{this.saving}}
                @state={{not this.data.personalization_disabled}}
                {{on "click" this.toggle}}
              />
            </div>
            {{#if this.data.personalization_disabled}}
              <p class="personalized-feed-preferences__description">
                {{i18n "personalized_feed.disabled_description"}}
              </p>
            {{else}}
              {{#if this.recommendationsUnavailable}}
                <p class="alert alert-info">
                  {{i18n
                    "personalized_feed.preparation.unavailable.description"
                  }}
                </p>
              {{/if}}
              <section
                class="personalized-feed-preferences__evidence"
                aria-labelledby="personalized-feed-evidence-title"
              >
                <h2
                  class="personalized-feed-preferences__heading"
                  id="personalized-feed-evidence-title"
                >
                  {{i18n "personalized_feed.evidence"}}
                </h2>
                <p class="personalized-feed-preferences__description">
                  {{i18n "personalized_feed.evidence_description"}}
                </p>
                {{#if this.data.seeds.length}}
                  <ul class="personalized-feed-preferences__list">
                    {{#each this.data.seeds key="id" as |seed|}}
                      <li
                        class="personalized-feed-preferences__seed
                          {{if seed.excluded '--excluded'}}"
                        data-seed-id={{seed.id}}
                      >
                        <div
                          class="personalized-feed-preferences__seed-details"
                        >
                          <span
                            class="personalized-feed-preferences__seed-title"
                          >
                            {{seed.title}}
                          </span>
                          {{#if seed.excluded}}
                            <span
                              class="personalized-feed-preferences__seed-status"
                            >
                              {{i18n "personalized_feed.excluded_seed"}}
                            </span>
                          {{/if}}
                        </div>
                        <DButton
                          class="btn-default btn-small personalized-feed-preferences__seed-action"
                          @action={{fn this.toggleSeed seed}}
                          @disabled={{this.saving}}
                          @label={{if
                            seed.excluded
                            "personalized_feed.restore_seed"
                            "personalized_feed.exclude_seed"
                          }}
                          @translatedAriaLabel={{i18n
                            (if
                              seed.excluded
                              "personalized_feed.restore_seed_title"
                              "personalized_feed.exclude_seed_title"
                            )
                            title=seed.title
                          }}
                        />
                      </li>
                    {{/each}}
                  </ul>
                {{else}}
                  <p class="personalized-feed-preferences__empty">
                    {{i18n "personalized_feed.no_evidence"}}
                  </p>
                {{/if}}
              </section>
            {{/if}}
          {{/if}}
        </DConditionalLoadingSection>
      </:body>
      <:footer>
        <span class="personalized-feed-preferences__save-hint">
          {{i18n "personalized_feed.automatic_save"}}
        </span>
        <DButton
          class="btn-primary personalized-feed-preferences__done"
          @action={{@closeModal}}
          @label="done"
        />
      </:footer>
    </DModal>
  </template>
}
