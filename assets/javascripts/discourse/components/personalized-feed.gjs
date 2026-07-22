import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { concat, fn } from "@ember/helper";
import { action } from "@ember/object";
import { service } from "@ember/service";
import DButton from "discourse/components/d-button";
import { ajax } from "discourse/lib/ajax";
import { eq } from "discourse/truth-helpers";
import dConcatClass from "discourse/ui-kit/helpers/d-concat-class";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";

const PREFERENCES = [
  { mode: "automatic", label: "personalized_feed.preferences.automatic" },
  { mode: "more", label: "personalized_feed.preferences.more" },
  { mode: "less", label: "personalized_feed.preferences.less" },
  { mode: "preferred", label: "personalized_feed.preferences.preferred" },
  { mode: "muted", label: "personalized_feed.preferences.muted" },
];

export default class PersonalizedFeed extends Component {
  @service a11y;

  @tracked refreshedData;
  @tracked savingInterestId;
  @tracked error;

  preferences = PREFERENCES;

  get data() {
    return this.refreshedData ?? this.args.data;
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
      this.refreshedData = await ajax("/personalized-feed.json");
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
    <main class="personalized-feed" ...attributes>
      <header class="personalized-feed__header">
        <h1>{{i18n "personalized_feed.title"}}</h1>
        <p>{{i18n "personalized_feed.description"}}</p>
      </header>

      {{#if this.error}}
        <div class="alert alert-error" data-test-personalized-feed-error>
          {{this.error}}
        </div>
      {{/if}}

      <div class="personalized-feed__layout">
        <section
          class="personalized-feed__topics"
          aria-labelledby="personalized-feed-topics-title"
        >
          <h2 id="personalized-feed-topics-title" class="sr-only">
            {{i18n "personalized_feed.recommended_topics"}}
          </h2>

          {{#if this.data.feed_items.length}}
            <ol class="personalized-feed__topic-list">
              {{#each this.data.feed_items as |item|}}
                <li>
                  <article
                    class="personalized-feed-card"
                    data-topic-id={{item.topic.id}}
                  >
                    <header class="personalized-feed-card__header">
                      <h2 class="personalized-feed-card__title">
                        <a
                          href={{concat
                            "/t/"
                            item.topic.slug
                            "/"
                            item.topic.id
                          }}
                          class="personalized-feed-card__link"
                        >
                          {{item.topic.title}}
                        </a>
                      </h2>
                    </header>

                    <ul
                      class="personalized-feed-card__reasons"
                      aria-label={{i18n "personalized_feed.why_recommended"}}
                    >
                      {{#each item.reasons as |reason|}}
                        <li class="personalized-feed-card__reason">
                          {{#if (eq reason.kind "hot")}}
                            {{dIcon "fire"}}
                            <span>{{i18n
                                "personalized_feed.reasons.hot"
                              }}</span>
                          {{else if (eq reason.kind "editorial")}}
                            {{dIcon "bullhorn"}}
                            <span>
                              {{i18n
                                "personalized_feed.reasons.editorial"
                                name=reason.interest_name
                              }}
                            </span>
                          {{else}}
                            {{dIcon "wand-magic-sparkles"}}
                            <span>
                              {{i18n
                                "personalized_feed.reasons.interest"
                                name=reason.interest_name
                              }}
                            </span>
                          {{/if}}
                        </li>
                      {{/each}}
                    </ul>

                    <footer class="personalized-feed-card__stats">
                      <span>
                        {{dIcon "far-eye"}}
                        {{i18n
                          "personalized_feed.stats.views"
                          count=item.topic.views
                        }}
                      </span>
                      <span>
                        {{dIcon "reply"}}
                        {{i18n
                          "personalized_feed.stats.replies"
                          count=item.topic.reply_count
                        }}
                      </span>
                      <span>
                        {{dIcon "heart"}}
                        {{i18n
                          "personalized_feed.stats.likes"
                          count=item.topic.like_count
                        }}
                      </span>
                    </footer>
                  </article>
                </li>
              {{/each}}
            </ol>
          {{else}}
            <div
              class="personalized-feed__empty"
              data-test-personalized-feed-empty
            >
              <h2>{{i18n "personalized_feed.empty.title"}}</h2>
              <p>{{i18n "personalized_feed.empty.description"}}</p>
            </div>
          {{/if}}
        </section>

        <aside
          class="personalized-feed__interests"
          aria-labelledby="personalized-feed-interests-title"
        >
          <h2 id="personalized-feed-interests-title">
            {{i18n "personalized_feed.your_interests"}}
          </h2>
          <p>{{i18n "personalized_feed.interests_description"}}</p>

          <ul class="personalized-feed__interest-list">
            {{#each this.data.interests as |interest|}}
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

          <details class="personalized-feed__explanation">
            <summary>{{i18n "personalized_feed.how_it_works"}}</summary>
            <p>{{i18n "personalized_feed.how_it_works_description"}}</p>
          </details>
        </aside>
      </div>
    </main>
  </template>
}
