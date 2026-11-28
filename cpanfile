requires 'Mojolicious', '>= 9.34';
requires 'Mojolicious::Plugin::Webpack';
requires 'Mojo::Pg',         '>= 4.27';
requires 'Minion',           '>= 10.27';
requires 'Cpanel::JSON::XS', '>= 4.09';
requires 'File::Unpack2', '>= 2.03';
requires 'HTML::Parser';
requires 'IPC::Run';
requires 'Cavil::Matcher', '>= 1.04';
recommends 'Spooky::Patterns::XS';    # alternative pattern engine, loaded only when "matcher => 'spooky'" is configured
requires 'Mojolicious::Plugin::OAuth2';
requires 'Mojo::JWT';
requires 'BSD::Resource';
requires 'Term::ProgressBar';
requires 'Algorithm::Diff';
requires 'IO::Socket::SSL', '>= 2.009';
requires 'Text::Diff';
requires 'Text::Glob';
requires 'Try::Tiny';
requires 'YAML::XS';
requires 'JSON::Schema::Tiny';
requires 'autovivification';    # JSON::Schema::Tiny 0.035 uses it but only declares it for develop
requires 'Digest::SHA1';
requires 'MCP', '>= 0.07';
requires 'CommonMark';
requires 'CryptX';
