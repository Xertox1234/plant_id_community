import { Link } from 'react-router-dom';
import { DELETED_AUTHOR_USERNAME } from '../../utils/forumAuthor';
import { specimenAvatar } from '../../utils/forumAvatars';
import { userProfilePath } from '../../utils/forumUrls';
import type { MemberCard } from '../../types/events';

const FACE = { sm: 'h-6 w-6', md: 'h-7 w-7' };

export function MemberFace({
  member,
  size = 'sm',
}: {
  member: MemberCard;
  size?: keyof typeof FACE;
}) {
  return (
    <img
      src={member.avatar_url ?? specimenAvatar(member.username)}
      alt=""
      loading="lazy"
      className={`${FACE[size]} flex-none rounded-full border border-line-2 bg-surface-2 object-cover`}
    />
  );
}

interface MemberNameProps {
  member: MemberCard;
  size?: keyof typeof FACE;
  className?: string;
}

/** A member's face and username, linked to their profile while they have one. */
export default function MemberName({ member, size = 'sm', className = '' }: MemberNameProps) {
  const { username } = member;
  const look = `inline-flex min-h-11 max-w-full items-center sm:min-h-9 ${
    size === 'md' ? 'gap-2.5' : 'gap-2'
  } ${className}`;
  const content = (
    <>
      <MemberFace member={member} size={size} />
      <span className="truncate">{username || DELETED_AUTHOR_USERNAME}</span>
    </>
  );
  if (!username || username === DELETED_AUTHOR_USERNAME) {
    return <span className={look}>{content}</span>;
  }
  return (
    <Link
      to={userProfilePath(username)}
      className={`${look} rounded-xs underline-offset-3 hover:underline focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80`}
    >
      {content}
    </Link>
  );
}
