import { concat } from "@ember/helper";
import DResponsiveTable from "discourse/ui-kit/d-responsive-table";
import { i18n } from "discourse-i18n";

export default <template>
  <section class="personalized-feed-admin">
    <h2>{{i18n "personalized_feed.admin.title"}}</h2>
    <p>{{i18n "personalized_feed.admin.description"}}</p>
    {{#unless @model.embeddings_available}}<p class="alert alert-warning">{{i18n
          "personalized_feed.admin.embeddings_unavailable"
        }}</p>{{/unless}}
    {{#if @model.health.last_error}}<p class="alert alert-warning">{{i18n
          "personalized_feed.admin.retrieval_error"
        }}
        {{@model.health.last_error}}</p>{{/if}}
    <dl>
      <dt>{{i18n "personalized_feed.admin.sessions"}}</dt><dd
      >{{@model.sessions}}</dd>
      <dt>{{i18n "personalized_feed.admin.personalized_availability"}}</dt>
      <dd>{{i18n
          "personalized_feed.admin.ratio"
          numerator=@model.eligible_personalized_visits
          denominator=@model.measured_visits
        }}</dd>
      <dt>{{i18n "personalized_feed.admin.personalized_first_page"}}</dt>
      <dd>{{i18n
          "personalized_feed.admin.ratio"
          numerator=@model.personalized_first_page_topics
          denominator=@model.first_page_topics
        }}</dd>
      <dt>{{i18n "personalized_feed.admin.served"}}</dt><dd
      >{{@model.served}}</dd>
      <dt>{{i18n "personalized_feed.admin.exposed"}}</dt><dd
      >{{@model.exposed}}</dd>
      <dt>{{i18n "personalized_feed.admin.opened"}}</dt><dd
      >{{@model.opened}}</dd>
      <dt>{{i18n "personalized_feed.admin.users"}}</dt><dd>{{@model.users}}</dd>
    </dl>
    {{#if @model.by_method}}
      <h3>{{i18n "personalized_feed.admin.methods_title"}}</h3>
      <p>{{i18n "personalized_feed.admin.methods_description"}}</p>
      {{! DResponsiveTable supplies the table role for these rows. }}
      {{! template-lint-disable require-context-role }}
      <DResponsiveTable
        @ariaLabel={{i18n "personalized_feed.admin.methods_title"}}
        @className="personalized-feed-admin__methods"
      >
        <:header>
          <div class="directory-table__row" role="row">
            <div class="directory-table__column-header" role="columnheader">
              {{i18n "personalized_feed.admin.method"}}
            </div>
            <div class="directory-table__column-header" role="columnheader">
              {{i18n "personalized_feed.admin.visits_with_matches"}}
            </div>
            <div class="directory-table__column-header" role="columnheader">
              {{i18n "personalized_feed.admin.topics_with_contribution"}}
            </div>
            <div class="directory-table__column-header" role="columnheader">
              {{i18n "personalized_feed.admin.empty_visits"}}
            </div>
            <div class="directory-table__column-header" role="columnheader">
              {{i18n "personalized_feed.admin.opens_and_exposures"}}
            </div>
            <div class="directory-table__column-header" role="columnheader">
              {{i18n "personalized_feed.admin.preparations"}}
            </div>
          </div>
        </:header>
        <:body>
          {{#each-in @model.by_method as |method counts|}}
            <div
              class="directory-table__row"
              data-recommendation-method={{method}}
              role="row"
            >
              <div class="directory-table__cell" role="rowheader">
                {{i18n (concat "personalized_feed.admin.methods." method)}}
              </div>
              <div class="directory-table__cell" role="cell">
                {{i18n
                  "personalized_feed.admin.ratio"
                  numerator=counts.eligible_visits
                  denominator=counts.visits
                }}
              </div>
              <div class="directory-table__cell" role="cell">
                {{i18n
                  "personalized_feed.admin.ratio"
                  numerator=counts.personalized_topics
                  denominator=counts.first_page_topics
                }}
              </div>
              <div class="directory-table__cell" role="cell">
                {{counts.empty_visits}}
              </div>
              <div class="directory-table__cell" role="cell">
                {{i18n
                  "personalized_feed.admin.ratio"
                  numerator=counts.opened
                  denominator=counts.exposed
                }}
              </div>
              <div class="directory-table__cell" role="cell">
                {{counts.preparations}}
              </div>
            </div>
          {{/each-in}}
        </:body>
      </DResponsiveTable>
      {{! template-lint-enable require-context-role }}
    {{/if}}
  </section>
</template>
