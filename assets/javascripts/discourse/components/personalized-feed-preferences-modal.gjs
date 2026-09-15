import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import DButton from "discourse/ui-kit/d-button";
import DModal from "discourse/ui-kit/d-modal";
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

  async load() {
    try {
      this.data = await ajax("/personalized-feed/preferences.json");
    } catch {
      this.error = i18n("personalized_feed.error");
    }
  }

  @action
  async toggle() {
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
      @title={{i18n "personalized_feed.tune"}}
      @closeModal={{@closeModal}}
      class="personalized-feed-preferences"
    >
      <:body>
        <p>{{i18n "personalized_feed.explanation"}}</p>
        {{#if this.error}}<div
            class="alert alert-error"
            role="alert"
          >{{this.error}}</div>{{/if}}
        {{#if this.data}}
          <label class="checkbox-label">
            <input
              type="checkbox"
              checked={{this.data.personalization_disabled}}
              disabled={{this.saving}}
              {{on "change" this.toggle}}
            />
            {{i18n "personalized_feed.opt_out"}}
          </label>
          {{#if this.data.personalization_disabled}}
            <p>{{i18n "personalized_feed.disabled_description"}}</p>
          {{else}}
            {{#unless this.data.embeddings_available}}<p
                class="alert alert-info"
              >{{i18n "personalized_feed.fallback"}}</p>{{/unless}}
            <h3>{{i18n "personalized_feed.evidence"}}</h3>
            <p>{{i18n "personalized_feed.evidence_description"}}</p>
            <ul>
              {{#each this.data.seeds as |seed|}}
                <li data-seed-id={{seed.id}}>
                  <span>{{seed.title}}</span>
                  <DButton
                    @label={{if
                      seed.excluded
                      "personalized_feed.restore_seed"
                      "personalized_feed.exclude_seed"
                    }}
                    @action={{fn this.toggleSeed seed}}
                    @disabled={{this.saving}}
                  />
                </li>
              {{else}}
                <li>{{i18n "personalized_feed.no_evidence"}}</li>
              {{/each}}
            </ul>
          {{/if}}
        {{/if}}
      </:body>
    </DModal>
  </template>
}
