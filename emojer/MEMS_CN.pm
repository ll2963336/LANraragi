package LANraragi::Plugin::Metadata::MEMS_CN;

use strict;
use warnings;
use utf8;
use Mojo::JSON qw(decode_json);
use LANraragi::Utils::Logging qw(get_plugin_logger);
use File::Basename qw(basename);
use Mojo::Util qw(html_unescape);
use List::Util qw(uniq);
use LANraragi::Utils::Generic qw(exec_with_lock_pure);
use LANraragi::Utils::Redis qw(redis_decode);
use LANraragi::Utils::Tags qw(split_tags_to_array rewrite_tags);
use LANraragi::Utils::Database qw(get_archive get_computed_tagrules set_tags);
use LANraragi::Model::Config;

# 保留插件标识和参数顺序，继续使用已保存的配置和脚本调用方式。
sub plugin_info {

    return (
        # Standard metadata:
        name        => 'Mayriad\'s EH Master Script CN',
        type        => 'metadata',
        namespace   => 'memscnplugin',
        author      => 'Mayriad & EmoJERJ',
        version     => '1.4.7',
        description => 'Accurately retrieves metadata from e-hentai.org using the identifiers appended to the '
          . 'filenames of archives downloaded by Mayriad\'s EH Master Script, with Chinese tag translation support.',
        icon => 'data:image/png;base64,AAABAAEAEBAAAAEAIABoBAAAFgAAACgAAAAQAAAAIAAAAAEAIAAAAAAAAAQAAAAAAAAAAAAAA'
          . 'AAAAAAAAAD///8A////AP///wD///8A////AP///wD///8A////AP///wD///8A////AP///wD///8A////AP///wD///8A////AP///wD'
          . '///8A////AP///wD///8A////AP///wD///8A////AP///wD///8A////AP///wD///8A////AP///wARBmb/EQZm/xEGZv8RBmb/EQZm/'
          . '////wD///8A////ABEGZv8RBmb/////AP///wARBmb/EQZm/////wD///8AEQZm/xEGZv8RBmb/EQZm/xEGZv////8A////AP///wARBmb'
          . '/EQZm/////wD///8AEQZm/xEGZv////8A////ABEGZv8RBmb/////AP///wD///8A////AP///wD///8AEQZm/xEGZv////8A////ABEGZ'
          . 'v8RBmb/////AP///wARBmb/EQZm/////wD///8A////AP///wD///8A////ABEGZv8RBmb/////AP///wARBmb/EQZm/////wD///8AEQZ'
          . 'm/xEGZv////8A////AP///wD///8A////AP///wARBmb/EQZm/////wD///8AEQZm/xEGZv////8A////ABEGZv8RBmb/EQZm/xEGZv///'
          . '/8AEQZm/xEGZv////8AEQZm/xEGZv8RBmb/EQZm/xEGZv8RBmb/////AP///wARBmb/EQZm/xEGZv8RBmb/////ABEGZv8RBmb/////ABE'
          . 'GZv8RBmb/EQZm/xEGZv8RBmb/EQZm/////wD///8AEQZm/xEGZv////8A////AP///wD///8A////AP///wARBmb/EQZm/////wD///8AE'
          . 'QZm/xEGZv////8A////ABEGZv8RBmb/////AP///wD///8A////AP///wD///8AEQZm/xEGZv////8A////ABEGZv8RBmb/////AP///wA'
          . 'RBmb/EQZm/////wD///8A////AP///wD///8A////ABEGZv8RBmb/////AP///wARBmb/EQZm/////wD///8AEQZm/xEGZv8RBmb/EQZm/'
          . 'xEGZv////8A////AP///wARBmb/EQZm/////wD///8AEQZm/xEGZv////8A////ABEGZv8RBmb/EQZm/xEGZv8RBmb/////AP///wD///8'
          . 'AEQZm/xEGZv////8A////ABEGZv8RBmb/////AP///wD///8A////AP///wD///8A////AP///wD///8A////AP///wD///8A////AP///'
          . 'wD///8A////AP///wD///8A////AP///wD///8A////AP///wD///8A////AP///wD///8A////AP///wD///8A////AP///wD///8A//8'
          . 'AAP//AACDmQAAg5kAAJ+ZAACfmQAAn5kAAISBAACEgQAAn5kAAJ+ZAACfmQAAg5kAAIOZAAD//wAA//8AAA==',

        # Custom arguments:
        parameters => [
            {   type => 'bool',
                desc => '如果可用，请保存原始标题，而不是英文或罗马拼音标题'
            },
            { type => 'bool', desc => '获取额外的时间戳（发布时间）和上传者元数据' },
            { type => 'bool', desc => '使用 ExHentai 链接作为来源而不是 E-Hentai 链接' },
            { type => 'string', desc => 'EhTagTranslation项目的JSON数据库文件(db.text.json)的绝对路径' }
        ],
        oneshot_arg => '输入有效的 EH 画廊 URL 以将此 EH 画廊的元数据复制到此 LANraragi 存档',
        cooldown    => 4
    );
}

my $gallery_url = qr{(?:https?://)?(?:e-hentai|exhentai)\.org/g/(\d+)/([0-9a-z]+)(?:[/?#].*)?}i;

# 手动指定的画廊优先。历史数据可能同时包含新旧来源，取最后写入的 EH 链接。
sub gallery_identifiers {
    my ($info) = @_;
    my $url = $info->{oneshot_param} // '';
    if ( $url =~ /\S/ ) {
        return ( $1, lc $2 ) if $url =~ /^\s*$gallery_url\s*$/;
        return;
    }
    for my $tag ( reverse split_tags_to_array( $info->{existing_tags} // '' ) ) {
        return ( $1, lc $2 ) if $tag =~ /^source:\s*$gallery_url$/i;
    }
    my $name = basename( $info->{file_path} // '' );
    return ( $1, lc $2 ) if $name =~ /\[GID\s+(\d+)\s+GT\s+([0-9a-z]+)\]/i;
    return;
}

sub get_tags {
    my ( undef, $info, $japanese, $extra, $use_exhentai, $db_path ) = @_;
    my ( $gid, $token ) = gallery_identifiers($info);
    return ( error => '未找到有效的 EH 画廊链接或文件名中的 GID 和 GT。' ) unless defined $gid;

    # 同一次 gdata 响应包含标题、标签、分类和评分。侧载时不依赖内置插件的加载顺序。
    require LANraragi::Plugin::Metadata::EHentai;
    my $response = LANraragi::Plugin::Metadata::EHentai::get_json_from_EH( $info->{user_agent}, $gid, $token );
    my $data = ref($response) eq 'HASH' && ref( $response->{gmetadata} ) eq 'ARRAY'
      ? $response->{gmetadata}[0] : undef;
    return ( error => "EH 未返回画廊 $gid 的有效元数据，原标签已保留。" )
      unless ref($data) eq 'HASH' && !$data->{error} && ref( $data->{tags} ) eq 'ARRAY' && length $data->{title};

    my $title = $japanese && length $data->{title_jpn} ? $data->{title_jpn} : $data->{title};
    my @tags = @{ $data->{tags} };
    my $category = lc( $data->{category} // '' );
    # 词库以 reclass 收录分类。没有启用翻译时保留旧版的两种分类标签。
    my $dict = translation_database($db_path);
    if ( length $category ) {
        push @tags, "category:$category" unless $dict;
        push @tags, "reclass:$category";
    }
    @tags = map { translate_tag( $_, $dict ) } @tags if $dict;
    if ($extra) {
        push @tags, "uploader:$data->{uploader}" if length $data->{uploader};
        push @tags, "timestamp:$data->{posted}" if length $data->{posted};
    }
    my $stars = rating_to_stars( $data->{rating} );
    push @tags, "rating:$stars" if length $stars;
    my $host = $use_exhentai ? 'exhentai.org' : 'e-hentai.org';
    push @tags, "source:$host/g/$gid/$token";

    # 脚本和直接调用方依赖即时更新。编辑页还要用返回的原始标签生成 new_tags，
    # 否则再次保存会用页面上的旧值覆盖刚抓到的标签。两条路径各应用一次标签规则。
    my $tags = join ', ', uniq @tags;
    save_tags( $info->{archive_id}, $tags ) if $info->{archive_id};
    get_plugin_logger()->info("MEMS_CN: fetched gallery $gid, " . scalar(@tags) . " tags");
    return ( title => html_unescape($title), tags => $tags );
}

# 仅替换本次实际获得且未被规则过滤的字段，不影响其他站点的来源或手动标签。
sub replacement_key {
    my ($tag) = @_;
    return 'eh_source' if $tag =~ /^source:\s*$gallery_url$/i;
    return lc $1 if $tag =~ /^(artist|group|rating|timestamp|uploader):\S/i;
    return '';
}

sub save_tags {
    my ( $id, $tags ) = @_;
    my @incoming = split_tags_to_array($tags);
    if ( LANraragi::Model::Config->enable_tagrules ) {
        my @rules = get_computed_tagrules();
        @incoming = rewrite_tags( \@incoming, \@rules );
    }
    my %replace = map { replacement_key($_) => 1 } @incoming;
    delete $replace{''};

    # 网络请求结束后才加锁，重新读取当前标签，避免覆盖抓取期间保存的修改。
    my ($locked) = exec_with_lock_pure( ["archive-write:$id"], sub {
        my %archive = get_archive($id);
        die "Archive $id no longer exists.\n" unless $archive{file};
        my @old = split_tags_to_array( redis_decode( $archive{tags} // '' ) );
        my %fresh = map { $_ => 1 } @incoming;
        my @keep = grep { !$replace{ replacement_key($_) } || $fresh{$_} } @old;
        my $merged = join ',', uniq( @keep, @incoming );
        set_tags( $id, $merged, 0 ) if $merged ne join( ',', @old );
    } );
    die "Archive $id is being edited. Please retry.\n" unless $locked;
}

# 沿用原有星级阈值。无评分时不生成 rating，保留本地星级。
sub rating_to_stars {
    my ($rating) = @_;
    return '' unless defined $rating && $rating =~ /^\d+(?:\.\d+)?$/ && $rating > 0 && $rating <= 5;
    return '⭐' x ( 1 + grep { $rating >= $_ } ( 1.7, 2.7, 3.7, 4.7 ) );
}

# 每个工作进程只缓存最近一次成功加载的词库，替换文件或原地更新时自动重载。
my ( $cached_key, $cached_db );
sub translation_database {
    my ($path) = @_;
    return unless $path && $path ne '0';
    my @stat = stat $path;
    die "Cannot read EhTagTranslation file $path: $!\n" unless @stat;
    my $key = join "\0", $path, @stat[ 0, 1, 7, 9, 10 ];
    return $cached_db if defined $cached_key && $key eq $cached_key;

    open my $fh, '<:raw', $path or die "Cannot open EhTagTranslation file $path: $!\n";
    my $json = decode_json( do { local $/; <$fh> } );
    die "Invalid EhTagTranslation database: $path\n"
      unless ref($json) eq 'HASH' && ref( $json->{data} ) eq 'ARRAY' && @{ $json->{data} };
    my %db = map { $_->{namespace} => $_ } @{ $json->{data} };
    $cached_db = \%db;
    $cached_key = $key;
    return $cached_db;
}

sub translate_tag {
    my ( $tag, $db ) = @_;
    my ( $ns, $key ) = split /:/, $tag, 2;
    return $tag unless defined $key && exists $db->{$ns};
    my $section = $db->{$ns};
    # 按字面值查表，括号、加号等符号属于标签本身。未收录的标签保留原文。
    my $entry = $section->{data}{$key};
    my $value = $entry && length $entry->{name} ? $entry->{name} : $key;
    my $name = $ns eq 'artist' || $ns eq 'group' ? $ns : ( $section->{frontMatters}{name} || $ns );
    return "$name:$value";
}

1;
