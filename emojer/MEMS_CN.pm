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
        version     => '1.5.0',
        description => '通过画廊链接或文件名中的 GID 和 GT 获取 EH 元数据，支持中文翻译。'
          . '成功后只保留原有的 date_added，其余标签全部替换。',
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
        oneshot_arg => '留空先从文件名、再从标题读取 GID 和 GT，或输入本次使用的 EH 画廊链接',
        cooldown    => 4
    );
}

sub get_tags {
    my ( undef, $info, $japanese, $extra, $use_exhentai, $db_path ) = @_;

    # 文件名优先。标题可能已经被上次抓取改写，不从目录或旧 source 标签推断画廊。
    my $identifier = qr/\[GID\s+([1-9]\d*)\s+GT\s+([0-9a-z]+)\]/i;
    my $name = basename( $info->{file_path} // '' );
    my ( $gid, $token ) = $name =~ $identifier;
    my $origin = 'filename';
    unless ( defined $gid ) {
        ( $gid, $token ) = ( $info->{archive_title} // '' ) =~ $identifier;
        $origin = 'title';
    }
    return ( error => '文件名和标题均缺少有效的 [GID 数字 GT 令牌] 标识，未修改标签。' )
      unless defined $gid;

    my $url = $info->{oneshot_param} // '';
    if ( $url =~ /\S/ ) {
        # 保留显式指定画廊的功能，手动链接仅覆盖本次请求。
        ( $gid, $token ) = $url =~ m{^\s*(?:https?://)?(?:e-hentai|exhentai)\.org/g/([1-9]\d*)/([0-9a-z]+)(?:[/?#].*)?\s*$}i;
        return ( error => '手动输入的 EH 画廊链接无效，未修改标签。' ) unless defined $gid;
        $origin = 'oneshot';
    }
    $token = lc $token;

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
    replace_tags( $info->{archive_id}, $tags ) if $info->{archive_id};
    get_plugin_logger()->info("MEMS_CN: fetched gallery $gid via $origin, " . scalar(@tags) . " tags");
    return ( title => html_unescape($title), tags => $tags );
}

sub replace_tags {
    my ( $id, $tags ) = @_;
    my @incoming = split_tags_to_array($tags);
    if ( LANraragi::Model::Config->enable_tagrules ) {
        my @rules = get_computed_tagrules();
        @incoming = rewrite_tags( \@incoming, \@rules );
    }
    # 入库时间只取自本地。空响应或规则过滤后仅剩来源等辅助信息时，不清空档案。
    @incoming = grep { length && !/^date_added:/i } @incoming;
    die "No usable gallery tags after filtering. Original tags kept.\n"
      unless grep { !/^(?:source|rating|timestamp|uploader):/i } @incoming;

    # 只在写入时加锁。一次覆盖整组标签，避免清空和写入之间出现空档。
    my ($locked) = exec_with_lock_pure( ["archive-write:$id"], sub {
        my %archive = get_archive($id);
        die "Archive $id no longer exists.\n" unless $archive{file};
        my @old = split_tags_to_array( redis_decode( $archive{tags} // '' ) );
        my @dates = grep { /^date_added:/i } @old;
        my $replacement = join ',', uniq( @dates, @incoming );
        set_tags( $id, $replacement, 0 ) if $replacement ne join( ',', @old );
    } );
    die "Archive $id is being edited. Please retry.\n" unless $locked;
}

# 沿用原有星级阈值。无评分时新标签中不包含 rating。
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
