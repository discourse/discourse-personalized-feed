import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { action } from "@ember/object";
import { service } from "@ember/service";
import ConditionalLoadingSpinner from "discourse/components/conditional-loading-spinner";
import DButton from "discourse/components/d-button";
import DModal from "discourse/components/d-modal";
import { ajax } from "discourse/lib/ajax";
import { eq } from "discourse/truth-helpers";
import dConcatClass from "discourse/ui-kit/helpers/d-concat-class";
import { i18n } from "discourse-i18n";

const PREFERENCES = [
  { mode: "automatic", label: "personalized_feed.preferences.automatic" },
  { mode: "more", label: "personalized_feed.preferences.more" },
  { mode: "less", label: "personalized_feed.preferences.less" },
  { mode: "preferred", label: "personalized_feed.preferences.preferred" },
  { mode: "muted", label: "personalized_feed.preferences.muted" },
];

export default class PersonalizedFeedInterestsModal extends Component {
  @service a11y;

  @tracked interests;
  @tracked loading = true;
  @tracked savingInterestId;
  @tracked error;

  preferences = PREFERENCES;

  constructor() {
    super(...arguments);
    this.loadInterests();
  }

  async loadInterests() {
    try {
      const response = await ajax("/personalized-feed/interests.json");
      this.interests = response.interests;
    } catch {
      this.error = i18n("personalized_feed.preference_error");
    } finally {
      this.loading = false;
    }
  }

  @action
  async updatePreference(interest, mode) {
    this.savingInterestId = interest.id;
    this.error = null;

    try {
      await ajax(`/personalized-feed/interests/${interest.id}.json`, {
        type: "PUT",
        data: { mode },
      });
      const response = await ajax("/personalized-feed/interests.json");
      this.interests = response.interests;
      this.a11y.announce(
        i18n("personalized_feed.preference_saved", { name: interest.name }),
        "polite"
      );
    } catch {
      this.error = i18n("personalized_feed.preference_error");
      this.a11y.announce(this.error, "assertive");
    } finally {
      this.savingInterestId = null;
    }
  }

  <template>
    <DModal
      @title={{i18n "personalized_feed.your_interests"}}
      @closeModal={{@closeModal}}
      class="personalized-feed-interests-modal"
    >
      <:body>
        <p>{{i18n "personalized_feed.interests_description"}}</p>

        {{#if this.error}}
          <div class="alert alert-error" data-test-personalized-feed-error>
            {{this.error}}
          </div>
        {{/if}}

        <ConditionalLoadingSpinner @condition={{this.loading}}>
          <ul class="personalized-feed-interests-modal__list">
            {{#each this.interests as |interest|}}
              <li
                class="personalized-feed-interest"
                data-interest={{interest.slug}}
              >
                <div class="personalized-feed-interest__summary">
                  <strong>{{interest.name}}</strong>
                  <span>
                    {{i18n
                      "personalized_feed.interest_weight"
                      weight=interest.effective_weight
                    }}
                  </span>
                </div>
                <div
                  class="personalized-feed-interest__controls"
                  aria-label={{i18n
                    "personalized_feed.preference_label"
                    name=interest.name
                  }}
                >
                  {{#each this.preferences as |preference|}}
                    <DButton
                      class={{dConcatClass
                        "personalized-feed-interest__control"
                        (if
                          (eq interest.preference preference.mode) "is-selected"
                        )
                      }}
                      @translatedLabel={{i18n preference.label}}
                      @action={{fn
                        this.updatePreference
                        interest
                        preference.mode
                      }}
                      @disabled={{eq this.savingInterestId interest.id}}
                      @ariaPressed={{eq interest.preference preference.mode}}
                    />
                  {{/each}}
                </div>
              </li>
            {{/each}}
          </ul>
        </ConditionalLoadingSpinner>

        <details class="personalized-feed-interests-modal__explanation">
          <summary>{{i18n "personalized_feed.how_it_works"}}</summary>
          <p>{{i18n "personalized_feed.how_it_works_description"}}</p>
        </details>
      </:body>
    </DModal>
  </template>
}
