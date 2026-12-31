import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import { or } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import DFilterInput from "discourse/ui-kit/d-filter-input";
import { i18n } from "discourse-i18n";

export default class PersonalizedFeedInterestPicker extends Component {
  @service siteSettings;

  @tracked term = "";
  @tracked matches;
  @tracked searching = false;
  @tracked error;
  #request = 0;

  get hasSearched() {
    return Array.isArray(this.matches);
  }

  @action
  update(event) {
    this.#request++;
    this.searching = false;
    this.error = null;
    this.term = event?.target?.value ?? "";
    this.matches = null;
  }

  @action
  async search(event) {
    event.preventDefault();
    if (this.args.busy || this.searching) {
      return;
    }
    const q = this.term.trim();
    if (q.length < this.siteSettings.min_search_term_length) {
      this.error = "search.too_short";
      return;
    }
    this.error = null;
    this.searching = true;
    const request = ++this.#request;
    try {
      const { topics } = await ajax("/personalized-feed/interests.json", {
        data: { q },
      });
      if (request === this.#request) {
        this.matches = topics;
      }
    } catch {
      if (request === this.#request) {
        this.error = "personalized_feed.search_error";
      }
    } finally {
      if (request === this.#request) {
        this.searching = false;
      }
    }
  }

  @action
  async add(topic) {
    if (await this.args.onChoose(topic, "more")) {
      this.update();
    }
  }

  <template>
    <form class="personalized-feed-interests" {{on "submit" this.search}}>
      <div class="personalized-feed-interests__search">
        <DFilterInput
          @filterAction={{this.update}}
          @onClearInput={{this.update}}
          @value={{this.term}}
          aria-label={{i18n "personalized_feed.find_topic"}}
          disabled={{@busy}}
          maxlength="100"
          placeholder={{i18n "personalized_feed.find_topic"}}
        />
        <DButton
          class="btn-default personalized-feed-interests__submit"
          @disabled={{or @busy this.searching}}
          @icon="magnifying-glass"
          @isLoading={{this.searching}}
          @label="personalized_feed.search"
          @type="submit"
        />
      </div>
      <div aria-live="polite" aria-busy={{this.searching}}>
        {{#if this.error}}
          <p class="personalized-feed-interests__message">{{i18n
              this.error
            }}</p>
        {{else if this.matches.length}}
          <ul class="personalized-feed-preferences__list">
            {{#each this.matches key="id" as |match|}}
              <li
                class="personalized-feed-interests__match"
                data-match-id={{match.id}}
              >
                <span>{{match.title}}</span>
                <DButton
                  class="btn-default btn-small personalized-feed-interests__add"
                  @action={{fn this.add match}}
                  @disabled={{@busy}}
                  @label="personalized_feed.more"
                  @translatedAriaLabel={{i18n
                    "personalized_feed.add_interest"
                    title=match.title
                  }}
                />
              </li>
            {{/each}}
          </ul>
        {{else if this.hasSearched}}
          <p class="personalized-feed-interests__message">
            {{i18n "personalized_feed.no_results"}}
          </p>
        {{/if}}
      </div>
    </form>
  </template>
}
