# SPDX-FileCopyrightText: SUSE LLC
# SPDX-License-Identifier: GPL-2.0-or-later

package Cavil;
use Mojo::Base 'Mojolicious', -signatures;

use Mojo::Pg;
use Cavil::Classifier;
use Cavil::Git;
use Cavil::Role qw(roles_with_capability);
use Cavil::Model::CommentTemplates;
use Cavil::Model::Notes;
use Cavil::Model::IgnoredFiles;
use Cavil::Model::Packages;
use Cavil::Model::Patterns;
use Cavil::Model::Products;
use Cavil::Model::Reports;
use Cavil::Model::Requests;
use Cavil::Model::Settings;
use Cavil::Model::UnpackExclusions;
use Cavil::Model::Users;
use Cavil::Model::APIKeys;
use Cavil::Model::BotTokens;
use Cavil::Model::AuditLog;
use Cavil::Model::Snippets;
use Cavil::Documents::DEP5;
use Cavil::Documents::Dossier;
use Cavil::Documents::Notice;
use Cavil::Documents::SPDX;
use Cavil::OBS;
use Cavil::Status;
use Cavil::Sync;
use Scalar::Util 'weaken';
use Mojo::File qw(path);

has classifier => sub { Cavil::Classifier->new };
has git        => sub { Cavil::Git->new };
has obs        => sub { Cavil::OBS->new };
has dep5       => sub ($self) {
  my $dep5 = Cavil::Documents::DEP5->new(app => $self);
  weaken $dep5->{app};
  return $dep5;
};
has notice => sub ($self) {
  my $notice = Cavil::Documents::Notice->new(app => $self);
  weaken $notice->{app};
  return $notice;
};
has dossier => sub ($self) {
  my $dossier = Cavil::Documents::Dossier->new(app => $self);
  weaken $dossier->{app};
  return $dossier;
};
has spdx => sub ($self) {
  my $spdx = Cavil::Documents::SPDX->new(app => $self);
  weaken $spdx->{app};
  return $spdx;
};
has status => sub ($self) {
  my $status = Cavil::Status->new(app => $self);
  weaken $status->{app};
  return $status;
};
has sync => sub ($self) {
  my $sync = Cavil::Sync->new(app => $self);
  weaken $sync->{app};
  return $sync;
};

our $VERSION = '2.013';

sub startup ($self) {

  my $file   = $ENV{CAVIL_CONF} || 'cavil.conf';
  my $config = $self->plugin(Config => {file => $file});
  $self->secrets($config->{secrets});

  if (my $classifier = $config->{classifier}) {
    $self->classifier->type($classifier->{type} // 'legacy')->url($classifier->{url})->token($classifier->{token});
  }

  # Avoid huge temp files in "/tmp"
  $ENV{MOJO_TMPDIR} = path($config->{tmp_dir})->make_path->to_string if $config->{tmp_dir};
  path($config->{checkout_dir})->make_path;
  $self->max_request_size($config->{max_request_size} // 262144000);

  if (my $obs = $config->{obs}) { $self->obs->config($obs) }
  if (my $git = $config->{git}) { $self->git->config($git) }

  # Short logs for systemd
  $self->log->short(1) if $self->mode eq 'production';

  push @{$self->commands->namespaces}, 'Cavil::Command';

  $self->sessions->default_expiration(1209600)->encrypted(1);

  $self->plugin('Cavil::Plugin::Helpers');

  # The default makes MOJO_WEBPACK_BUILD npm install babel and terser, which webpack.config.js does not use
  $self->plugin(Webpack => {process => []});

  $self->helper(pg => sub { state $pg = Mojo::Pg->new($config->{pg})->max_connections(1) });
  $self->plugin(Minion => {Pg => $self->pg});
  $self->plugin('Cavil::Task::Classify');
  $self->plugin('Cavil::Task::Import');
  $self->plugin('Cavil::Task::Unpack');
  $self->plugin('Cavil::Task::Index');
  $self->plugin('Cavil::Task::Analyze');
  $self->plugin('Cavil::Task::Cleanup');
  $self->plugin('Cavil::Task::ClosestMatch');
  $self->plugin('Cavil::Task::Documents');

  $self->plugin('Cavil::Plugin::Linux');

  my $mcp_action = $self->plugin('Cavil::Plugin::MCP');
  $self->types->type(mcp => 'text/plain;charset=utf-8');

  $self->renderer->compress(1);

  if (my $remove_after = $config->{minion_remove_after}) { $self->minion->remove_after($remove_after) }
  if (my $stuck_after  = $config->{minion_stuck_after})  { $self->minion->stuck_after($stuck_after) }
  $self->helper(
    packages => sub ($c) {
      state $pkgs = Cavil::Model::Packages->new(
        checkout_dir => $config->{checkout_dir},
        classifier   => $self->classifier,
        log          => $self->log,
        minion       => $self->minion,
        pg           => $c->pg
      );
    }
  );
  $self->helper(products => sub ($c) { state $pkgs = Cavil::Model::Products->new(pg => $c->pg) });
  $self->helper(
    reports => sub ($c) {
      state $reps = Cavil::Model::Reports->new(
        checkout_dir => $config->{checkout_dir},
        snippet_fold => $config->{snippet_fold},
        pg           => $c->pg
      );
    }
  );
  $self->helper(requests          => sub ($c) { state $reqs  = Cavil::Model::Requests->new(pg => $c->pg) });
  $self->helper(settings          => sub ($c) { state $sets  = Cavil::Model::Settings->new(pg => $c->pg) });
  $self->helper(unpack_exclusions => sub ($c) { state $excl  = Cavil::Model::UnpackExclusions->new(pg => $c->pg) });
  $self->helper(users             => sub ($c) { state $users = Cavil::Model::Users->new(pg => $c->pg) });
  $self->helper(
    ignored_files => sub ($c) { state $pkgs = Cavil::Model::IgnoredFiles->new(pg => $c->pg, log => $self->log) });
  $self->helper(
    comment_templates => sub ($c) { state $tmpl = Cavil::Model::CommentTemplates->new(pg => $c->pg, log => $self->log) }
  );

  my $cache = path($config->{cache_dir})->make_path;
  $self->helper(
    patterns => sub ($c) {
      state $patterns
        = Cavil::Model::Patterns->new(cache => $cache, pg => $c->pg, minion => $c->minion, log => $c->app->log);
    }
  );

  $self->helper(
    snippets => sub ($c) {
      state $snips = Cavil::Model::Snippets->new(
        checkout_dir => $config->{checkout_dir},
        pg           => $c->pg,
        snippet_fold => $config->{snippet_fold}
      );
    }
  );

  $self->helper(api_keys   => sub ($c) { state $keys   = Cavil::Model::APIKeys->new(pg => $c->pg) });
  $self->helper(bot_tokens => sub ($c) { state $tokens = Cavil::Model::BotTokens->new(pg => $c->pg) });

  $self->helper(notes     => sub ($c) { state $nts = Cavil::Model::Notes->new(pg => $c->pg) });
  $self->helper(audit_log => sub ($c) { state $log = Cavil::Model::AuditLog->new(pg => $c->pg) });

  # Migrations run only through the migrate command.
  my $path = $self->home->child('migrations', 'cavil.sql');
  $self->pg->migrations->name('legalqueue_api')->from_file($path);

  my $public    = $self->routes;
  my $bot       = $public->under('/')->to('Auth::Token#check');
  my $api_key   = $public->under('/')->to('Auth::APIKey#check');
  my $logged_in = $public->under('/' => {roles => []})->to('Auth#check');

  # Authorization is expressed by capability, not role: each gate accepts the roles that grant the
  # capability (see Cavil::Role and the Access Levels section of docs/Architecture.md). "curate" is
  # admin+lawyer, "infra" is admin only, so a lawyer can do all curation but not run the machine.
  my $can_infra    = $public->under('/' => {roles => roles_with_capability('infra')})->to('Auth#check');
  my $can_curate   = $public->under('/' => {roles => roles_with_capability('curate')})->to('Auth#check');
  my $can_propose  = $public->under('/' => {roles => roles_with_capability('propose')})->to('Auth#check');
  my $can_review   = $public->under('/' => {roles => roles_with_capability('review')})->to('Auth#check');
  my $can_classify = $public->under('/' => {roles => roles_with_capability('classify')})->to('Auth#check');
  my $can_upload   = $public->under('/' => {roles => roles_with_capability('upload_ephemeral')})->to('Auth#check');

  if (my $openid = $config->{openid}) {

    # The plugin fetches the OpenID configuration on registration, only the web server needs that
    my $loaded;
    $self->hook(
      before_server_start => sub ($server, $app) {
        return if $loaded++;
        $app->plugin(
          OAuth2 => {
            providers => {
              opensuse => {
                key            => $openid->{key},
                secret         => $openid->{secret},
                scope          => 'openid email profile',
                well_known_url => $openid->{well_known_url}
              },
            },
          }
        );
      }
    );
    $public->get('/login' => sub ($c) { $c->redirect_to('openid') });
    $public->any(['GET', 'POST'] => '/oidc/callback')->to('Auth::OpenIDConnect#login')->name('openid');
  }
  else { $public->get('/login')->to('Auth::Dummy#login')->name('login') }
  $public->get('/logout')->to('Auth#logout')->name('logout');
  $public->get(
    '/health' => sub ($c) {
      return $c->render(text => 'ok') if eval { $c->pg->db->query('SELECT 1') };
      $c->render(text => 'Database unavailable', status => 503);
    }
  );

  $self->plugin('Minion::Admin' => {route => $can_infra->any('/minion')});

  # Gated per section: everybody manages their own API keys, curators the comment templates, admins the rest
  $logged_in->get('/settings')->to('Settings#first');
  $logged_in->get('/settings/api-keys')->to('Settings#show', section => 'api-keys');
  $can_curate->get('/settings/comment-templates')->to('Settings#show', section => 'comment-templates');
  $can_infra->get('/settings/:section' =>
      [section => [qw(auto-accept excluded-files legal-reports bot-tokens retention sbom status)]])
    ->to('Settings#show')
    ->name('settings');
  $can_infra->get('/settings/<section>.json' => [section => [qw(auto-accept legal-reports retention sbom)]])
    ->to('Settings#section')
    ->name('settings_section');
  $can_infra->put('/settings/<section>.json' => [section => [qw(auto-accept legal-reports retention sbom)]])
    ->to('Settings#update_section')
    ->name('update_settings_section');
  $can_infra->get('/settings/bot-tokens.json')->to('Settings#list_bot_tokens')->name('settings_bot_tokens');
  $can_infra->get('/settings/status.json')->to('Settings#status')->name('settings_status');
  $can_infra->post('/settings/bot-tokens')->to('Settings#add_bot_token')->name('add_bot_token');
  $can_infra->delete('/settings/bot-tokens/<id:num>')->to('Settings#remove_bot_token')->name('remove_bot_token');
  $can_infra->post('/settings/excluded-files')->to('Settings#add_exclusion')->name('add_exclusion');
  $can_infra->delete('/settings/excluded-files/<id:num>')->to('Settings#remove_exclusion')->name('remove_exclusion');
  $can_infra->get('/pagination/settings/excluded-files')
    ->to('Pagination#excluded_files')
    ->name('pagination_excluded_files');

  $bot->get('/package/<id:num>')->to('Queue#package_status');
  $bot->patch('/package/<id:num>')->to('Queue#update_package');
  $bot->post('/packages')->to('Queue#create_package');
  $bot->post('/packages/upload')->to('Queue#upload_package');
  $bot->post('/packages/import/<id:num>')->to('Queue#import_package');
  $bot->patch('/products/*name')->to('Queue#update_product');
  $bot->delete('/products')->to('Queue#remove_product');
  $bot->post('/requests')->to('Queue#create_request');
  $bot->get('/requests')->to('Queue#list_requests');
  $bot->delete('/requests')->to('Queue#remove_request');
  $bot->get('/package/<id:num>/report' => [format => ['json', 'txt']])->to('Report#report', format => 'json');

  $bot->get('/source/<id:num>')->to('Report#source', format => 'json');

  $public->get('/api/package/:name' => sub ($c) { $c->redirect_to('package_api') });
  $public->get('/api/1.0/identify/:name/:checksum')->to('API#identify')->name('identify_api');
  $public->get('/api/1.0/package/:name')->to('API#status')->name('package_api');
  $public->get('/api/1.0/source')->to('API#source')->name('source_api');

  $public->get('/.well-known/oauth-protected-resource/*resource_path' => {resource_path => ''})
    ->to('OAuth#protected_resource')
    ->name('oauth_protected_resource');
  $public->get('/.well-known/oauth-authorization-server')->to('OAuth#metadata');
  $public->post('/oauth/register')->to('OAuth#register');
  $public->get('/oauth/authorize')->to('OAuth#authorize')->name('oauth_authorize');
  $public->post('/oauth/authorize')->to('OAuth#consent')->name('oauth_consent');
  $public->post('/oauth/token')->to('OAuth#token');

  $api_key->any('/mcp' => $mcp_action)->name('mcp');
  $api_key->get('/api/v1/whoami')->to('API#whoami')->name('whoami_api');
  $api_key->get('/api/v1/reports')->to('API#reports');
  $api_key->get('/api/v1/search')->to('API#package_search')->name('search_api');
  $api_key->post('/api/v1/packages/upload')->to('API#upload')->name('upload_api');
  $api_key->get('/api/v1/report/<id:num>' => [format => ['json', 'txt', 'mcp']])->to('Report#report');
  $api_key->get('/api/v1/documents/<id:num>/:key')->to('Report#document');

  $logged_in->get('/api_keys' => sub ($c) { $c->redirect_to('/settings/api-keys') });
  $logged_in->get('/api_keys/meta')->to('APIKeys#list_meta')->name('list_api_keys_meta');
  $logged_in->post('/api_keys')->to('APIKeys#create')->name('create_api_keys');
  $logged_in->delete('/api_keys/:id')->to('APIKeys#remove')->name('remove_api_keys');

  $public->get('/')->to('Reviewer#list_reviews')->name('dashboard');
  $public->get('/search')->to('Search#search')->name('search');
  $public->get('/package/autocomplete')->to('Search#autocomplete')->name('package_autocomplete');
  $public->get('/pagination/search/*name' => {name => ''})
    ->to('Pagination#review_search')
    ->name('pagination_review_search');
  $public->get('/reviews/recent')->to('Reviewer#list_recent')->name('reviews_recent');
  $logged_in->get('/reviews/ephemeral')->to('Reviewer#list_ephemeral')->name('reviews_ephemeral');
  $logged_in->get('/reviews/file_view/<id:num>/*file' => {file => ''})->to('Reviewer#file_view')->name('file_view');
  $logged_in->get('/reviews/file_view_meta/<id:num>/*file' => {file => ''})
    ->to('Reviewer#file_view_meta')
    ->name('file_view_meta');
  $logged_in->get('/reviews/file_raw/<id:num>/*file')->to('Reviewer#file_raw')->name('file_raw');
  $logged_in->get('/reviews/details/<id:num>')->to('Reviewer#details')->name('package_details');
  $logged_in->get('/reviews/meta/<id:num>')->to('Reviewer#meta')->name('package_meta');
  $logged_in->get('/reviews/tags' => [format => ['json']])->to('Reviewer#tags', format => 'json')->name('package_tags');
  $can_curate->patch('/reviews/tags/<id:num>')->to('Reviewer#set_tags')->name('set_package_tags');
  $logged_in->get('/reviews/report/<id:num>' => [format => ['json', 'txt']])
    ->to('Report#report', format => 'json')
    ->name('report');
  $logged_in->get('/reviews/report_details/<id:num>')->to('Report#details')->name('report_details');
  $logged_in->get('/reviews/report_state/<id:num>')->to('Report#report_state')->name('report_state');
  $logged_in->get('/reviews/report_artifacts/<id:num>')->to('Report#artifacts')->name('report_artifacts');
  $logged_in->get('/reviews/fetch_source/<id:num>' => [format => ['json']])->to('Report#source', format => 'json');
  $logged_in->get('/reviews/notes/recent'          => [format => ['html', 'json']])
    ->to('Notes#recent', format => 'html')
    ->name('recent_notes');
  $logged_in->get('/reviews/notes/tags' => [format => ['json']])->to('Notes#tags', format => 'json')->name('note_tags');
  $logged_in->get('/reviews/notes/<id:num>')->to('Notes#list')->name('list_notes');
  $logged_in->post('/reviews/notes/<id:num>')->to('Notes#create')->name('create_note');
  $logged_in->patch('/reviews/notes/<id:num>')->to('Notes#update')->name('update_note');
  $logged_in->patch('/reviews/notes/<id:num>/pin')->to('Notes#pin')->name('pin_note');
  $logged_in->delete('/reviews/notes/<id:num>')->to('Notes#remove')->name('remove_note');
  $logged_in->post('/reviews/notes/preview')->to('Notes#preview')->name('preview_note');
  $can_curate->post('/reviews/review_package/<id:num>')->to('Reviewer#review_package')->name('review_package');
  $can_review->post('/reviews/fasttrack_package/<id:num>')->to('Reviewer#fasttrack_package')->name('fasttrack_package');
  $can_curate->post('/reviews/reindex/<id:num>')->to('Reviewer#reindex_package')->name('reindex_package');
  $public->get('/pagination/reviews/open')->to('Pagination#open_reviews')->name('pagination_open_reviews');
  $public->get('/pagination/reviews/recent')->to('Pagination#recent_reviews')->name('pagination_recent_reviews');
  $logged_in->get('/pagination/reviews/ephemeral')
    ->to('Pagination#ephemeral_reviews')
    ->name('pagination_ephemeral_reviews');

  # A package is the default subject. Numeric ids are what leaves room for the same formats on a product or
  # a codestream later ("/documents/product/<name>/<key>") without moving these
  $logged_in->get('/documents/<id:num>/:key')->to('Report#document')->name('document');
  $logged_in->post('/documents/<id:num>/:key')->to('Report#generate_document')->name('generate_document');

  $public->get('/licenses')->to('License#list')->name('licenses');
  $public->get('/pagination/licenses/known')->to('Pagination#known_licenses')->name('pagination_known_licenses');
  $can_curate->get('/licenses/new_pattern')->to('License#new_pattern')->name('new_pattern');
  $can_curate->post('/licenses/create_pattern')->to('License#create_pattern')->name('create_pattern');
  $logged_in->get('/licenses/proposed')->to('License#proposed')->name('proposed_patterns');
  $logged_in->get('/licenses/missing')->to('License#missing')->name('missing_licenses');
  $logged_in->get('/licenses/proposed/stats')->to('License#proposal_stats')->name('proposed_patterns_stats');
  $logged_in->get('/licenses/proposed/meta')->to('License#proposed_meta')->name('proposed_patterns_meta');
  $logged_in->get('/licenses/recent')->to('License#recent')->name('recent_patterns');
  $logged_in->get('/licenses/recent/meta')->to('License#recent_meta')->name('recent_patterns_meta');

  $can_curate->get('/ignored-matches')->to('Ignore#list_matches')->name('list_ignored_matches');
  $can_curate->delete('/ignored-matches/<id:num>')->to('Ignore#remove_match')->name('remove_ignored_match');
  $can_curate->get('/pagination/matches/ignored')->to('Pagination#ignored_matches')->name('pagination_ignored_matches');

  $can_curate->get('/audit')->to('Reviewer#list_audit')->name('audit_log');
  $can_curate->get('/pagination/audit')->to('Pagination#audit_events')->name('pagination_audit_events');
  $can_curate->get('/ignored-files')->to('Ignore#list_globs')->name('list_globs');
  $can_curate->post('/ignored-files')->to('Ignore#add_glob')->name('add_ignore');
  $can_curate->delete('/ignored-files/<id:num>')->to('Ignore#remove_glob')->name('remove_ignored_file');
  $can_curate->get('/pagination/files/ignored')->to('Pagination#ignored_files')->name('pagination_ignored_files');

  # Reading templates is not gated on "curate", managers write review comments too and need the picker
  $logged_in->get('/comment-templates/all')->to('CommentTemplates#all')->name('all_comment_templates');
  $can_curate->get('/comment-templates' => sub ($c) { $c->redirect_to('/settings/comment-templates') });
  $can_curate->post('/comment-templates')->to('CommentTemplates#add')->name('add_comment_template');
  $can_curate->put('/comment-templates/<id:num>')->to('CommentTemplates#update')->name('update_comment_template');
  $can_curate->delete('/comment-templates/<id:num>')->to('CommentTemplates#remove')->name('remove_comment_template');
  $can_curate->get('/pagination/comment-templates')
    ->to('Pagination#comment_templates')
    ->name('pagination_comment_templates');

  # Public because of fine grained access controls (owner of proposal may remove it again)
  $public->post('/licenses/proposed/remove/:checksum')->to('License#remove_proposal')->name('proposed_remove');

  $logged_in->get('/licenses/autocomplete.json')->to('License#autocomplete')->name('license_autocomplete');
  $logged_in->get('/licenses/pattern/<id:num>.json')->to('License#pattern_detail')->name('pattern_detail');
  $can_curate->post('/licenses/pattern/<id:num>.json')->to('License#update_pattern_json')->name('update_pattern_json');
  $logged_in->get('/licenses/pattern/<id:num>/match_count.json')
    ->to('License#match_count_json')
    ->name('pattern_match_count');
  $public->get('/licenses/meta/*name' => {name => ''})->to('License#show_meta')->name('license_show_meta');
  $can_curate->post('/licenses/meta/*name' => {name => ''})
    ->to('License#update_patterns_json')
    ->name('update_patterns_json');
  $can_curate->get('/licenses/edit_pattern/<id:num>')->to('License#edit_pattern')->name('edit_pattern');
  $can_curate->post('/licenses/update_pattern/<id:num>')->to('License#update_pattern')->name('update_pattern');
  $can_curate->post('/licenses/update_patterns')->to('License#update_patterns')->name('update_patterns');
  $can_curate->delete('/licenses/remove_pattern/<id:num>')->to('License#remove_pattern')->name('remove_pattern');

  # ":id" would read the dot in "Apache-2.0" as a format separator
  $public->get('/licenses/text_meta')->to('License#text_meta')->name('license_text_meta');
  $public->get('/licenses/*name')->to('License#show')->name('license_show');

  $public->get('/products')->to('Product#list')->name('products');
  $public->get('/pagination/products/known')->to('Pagination#known_products')->name('pagination_known_products');
  $public->get('/products/*name')->to('Product#show')->name('product_show');
  $public->get('/pagination/products/summary/*name')->to('Product#ai_summary')->name('product_ai_summary');
  $public->get('/pagination/products/*name')->to('Pagination#product_reviews')->name('pagination_product_reviews');
  $can_curate->put('/products/*name/annotation')->to('Product#set_annotation')->name('product_set_annotation');

  $logged_in->get('/snippets')->to('Snippet#list')->name('snippets');
  $logged_in->get('/snippets/meta')->to('Snippet#list_meta')->name('snippets_meta');
  $can_classify->post('/snippets/<id:num>')->to('Snippet#approve')->name('approve_snippets');
  $logged_in->get('/snippet/edit/<id:num>')->to('Snippet#edit')->name('edit_snippet');
  $logged_in->get('/snippet/meta/<id:num>')->to('Snippet#meta')->name('snippet_meta');
  $logged_in->get('/snippet/smart_edit/<id:num>')->to('Snippet#smart_edit')->name('snippet_smart_edit');
  $public->post('/snippet/closest')->to('Snippet#closest')->name('snippet_closest');
  $can_propose->get('/snippets/from_file/:file/<start:num>/<end:num>')->to('Snippet#from_file')->name('new_snippet');
  $can_propose->get('/snippets/from_path/<package:num>/*file')->to('Snippet#from_path')->name('new_snippet_from_path');
  $can_propose->get('/snippets/match_checksum/<file:num>/<pattern:num>/<line:num>')
    ->to('Snippet#match_checksum')
    ->name('snippet_match_checksum');
  $can_propose->post('/snippet/batch_decision')->to('Snippet#batch_decision')->name('snippet_batch_decision');

  $logged_in->get('/stats')->to('Stats#index')->name('stats');
  $logged_in->get('/stats/meta')->to('Stats#meta')->name('stats_meta');

  $can_upload->get('/upload')->to('Upload#index')->name('upload');
  $can_upload->post('/upload')->to('Upload#store')->name('store_upload');
}

1;

=encoding utf8

=head1 NAME

Cavil - Legal Review System

=head1 SYNOPSIS

  use Cavil;

=head1 DESCRIPTION

L<Cavil> is a legal review system.

=head1 AUTHORS

Code:

=over 2

Sebastian Riedel, C<sriedel@suse.de>

Stephan Kulow, C<coolo@suse.de>
 
=back

License patterns:

=over 2

Ciaran Farrell, C<ciaran.farrell@suse.com>

Christopher De Nicolo, C<Christopher.DeNicolo@suse.com>

=back

=head1 COPYRIGHT AND LICENSE

 Copyright (C) 2018 SUSE Linux GmbH

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.

 This program is distributed in the hope that it will be useful,
 but WITHOUT ANY WARRANTY; without even the implied warranty of
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 GNU General Public License for more details.

 You should have received a copy of the GNU General Public License along
 with this program; if not, see <http://www.gnu.org/licenses/>.

=cut
