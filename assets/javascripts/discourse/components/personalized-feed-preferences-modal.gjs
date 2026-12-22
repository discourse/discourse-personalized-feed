import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { concat, fn } from "@ember/helper";
import { action } from "@ember/object";
import { service } from "@ember/service";
import DSegmentedControl from "discourse/components/d-segmented-control";
import { ajax } from "discourse/lib/ajax";
import { eq, not, or } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import DConditionalLoadingSection from "discourse/ui-kit/d-conditional-loading-section";
import DModal from "discourse/ui-kit/d-modal";
import { i18n } from "discourse-i18n";
import PersonalizedFeedInterestPicker from "./personalized-feed-interest-picker";

export default class PersonalizedFeedPreferencesModal extends Component {
  @service a11y;
  @service personalizedFeedTracker;

  @tracked data;
  @tracked seeds = [];
  @tracked view = "interests";
  @tracked offset = 0;
  @tracked error;
  @tracked busy = false;

  views = ["interests", "choices"].map((value) => ({
    value,
    label: i18n(`personalized_feed.${value}`),
  }));

  constructor() {
    super(...arguments);
    this.load(0);
  }

  get choices() {
    return this.data.choices.map((choice) => {
      const actions = [];
      if (choice.affinity) {
        actions.push({
          status: choice.affinity > 0 ? "more" : "less",
          mode: "automatic",
        });
      }
      if (choice.dismissed) {
        actions.push({ status: "hidden", mode: "undo" });
      }
      if (choice.excluded) {
        actions.push({ status: "excluded_seed", mode: "restore_seed" });
      }
      return { ...choice, actions };
    });
  }

  @action
  switchView(view) {
    this.view = view;
    this.seeds = this.data.seeds;
  }

  @action
  async load(offset, preserveSeeds = false) {
    this.busy = true;
    this.error = null;
    try {
      const data = await ajax("/personalized-feed/preferences.json", {
        data: { offset },
      });
      if (offset && !data.choices.length) {
        return await this.load(Math.max(0, offset - data.per_page));
      }
      this.data = data;
      this.offset = offset;
      if (preserveSeeds !== true) {
        this.seeds = data.seeds;
      }
    } catch {
      this.error = "load_error";
    } finally {
      this.busy = false;
    }
  }

  @action
  async change(topic, mode) {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.error = null;
    try {
      await this.personalizedFeedTracker.feedback(topic.id, mode, false);
      this.args.model.onChange();
      this.a11y.announce(i18n("personalized_feed.saved"), "polite");
      const keepFocus = mode === "exclude_seed" || mode === "restore_seed";
      if (this.view === "interests" && keepFocus) {
        // Keep the action in place so it can be undone without losing focus.
        this.seeds = this.seeds.map((seed) =>
          seed.id === topic.id
            ? { ...seed, excluded: mode === "exclude_seed" }
            : seed
        );
      }
      await this.load(
        this.view === "interests" ? 0 : this.offset,
        this.view === "interests" && keepFocus
      );
      return true;
    } catch {
      this.error = "error";
    } finally {
      this.busy = false;
    }
  }

  get previousOffset() {
    return Math.max(0, this.offset - this.data.per_page);
  }

  get nextOffset() {
    return this.offset + this.data.per_page;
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
        {{#if this.error}}
          <div class="alert alert-error" role="alert">
            {{i18n (concat "personalized_feed." this.error)}}
            {{#if (eq this.error "load_error")}}
              <DButton
                class="btn-default btn-small personalized-feed-preferences__retry"
                @action={{fn this.load this.offset}}
                @disabled={{this.busy}}
                @label="personalized_feed.retry_preparation"
              />
            {{/if}}
          </div>
        {{/if}}
        <DConditionalLoadingSection
          class="personalized-feed-preferences__content"
          @isLoading={{not (or this.data this.error)}}
        >
          {{#if this.data}}
            <DSegmentedControl
              class="personalized-feed-preferences__views"
              @items={{this.views}}
              @label="personalized_feed.tune"
              @name="personalized-feed-views"
              @onSelect={{this.switchView}}
              @value={{this.view}}
              disabled={{this.busy}}
            />
            {{#if (eq this.view "interests")}}
              <section
                class="personalized-feed-preferences__evidence"
                aria-label={{i18n "personalized_feed.interests"}}
              >
                <PersonalizedFeedInterestPicker
                  @busy={{this.busy}}
                  @onChoose={{this.change}}
                />
                {{#if this.seeds.length}}
                  <p class="personalized-feed-preferences__description">
                    {{i18n "personalized_feed.evidence_description"}}
                  </p>
                  <ul class="personalized-feed-preferences__list">
                    {{#each this.seeds key="id" as |seed|}}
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
                          >{{seed.title}}</span>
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
                          @action={{fn
                            this.change
                            seed
                            (if seed.excluded "restore_seed" "exclude_seed")
                          }}
                          @disabled={{this.busy}}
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
            {{else}}
              <section
                class="personalized-feed-preferences__choices"
                aria-label={{i18n "personalized_feed.choices"}}
              >
                <p class="personalized-feed-preferences__description">
                  {{i18n "personalized_feed.choices_description"}}
                </p>
                {{#if this.choices.length}}
                  <ul class="personalized-feed-preferences__list">
                    {{#each this.choices key="id" as |choice|}}
                      <li
                        class="personalized-feed-preferences__choice"
                        data-choice-id={{choice.id}}
                      >
                        <span>{{choice.title}}</span>
                        {{#each choice.actions key="mode" as |item|}}
                          <div
                            class="personalized-feed-preferences__choice-detail"
                          >
                            {{i18n (concat "personalized_feed." item.status)}}
                            <DButton
                              class="btn-default btn-small personalized-feed-preferences__reset"
                              data-mode={{item.mode}}
                              @action={{fn this.change choice item.mode}}
                              @disabled={{this.busy}}
                              @label={{concat "personalized_feed." item.mode}}
                              @translatedAriaLabel={{i18n
                                (concat "personalized_feed." item.mode "_title")
                                title=choice.title
                              }}
                            />
                          </div>
                        {{/each}}
                      </li>
                    {{/each}}
                  </ul>
                  {{#if (or this.offset this.data.more_choices)}}
                    <div class="personalized-feed-preferences__pagination">
                      <DButton
                        class="btn-default btn-small personalized-feed-preferences__newer"
                        @action={{fn this.load this.previousOffset}}
                        @disabled={{or this.busy (not this.offset)}}
                        @label="personalized_feed.newer"
                      />
                      <DButton
                        class="btn-default btn-small personalized-feed-preferences__older"
                        @action={{fn this.load this.nextOffset}}
                        @disabled={{or this.busy (not this.data.more_choices)}}
                        @label="personalized_feed.older"
                      />
                    </div>
                  {{/if}}
                {{else}}
                  <p class="personalized-feed-preferences__empty">
                    {{i18n "personalized_feed.no_choices"}}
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
