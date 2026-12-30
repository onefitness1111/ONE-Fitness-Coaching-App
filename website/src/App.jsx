import { useEffect, useId, useMemo, useRef, useState } from "react";
import {
  Apple,
  ArrowRight,
  CalendarDays,
  CreditCard,
  Dumbbell,
  LayoutDashboard,
  Mail,
  Menu,
  MessageCircle,
  Phone,
  Share2,
  Trophy,
  UserPlus,
  X,
} from "lucide-react";
import "./index.css";
import { APP_STORE_URL, getDownloadOptions } from "./storeLinks.js";
const PORTAL_LOGIN_URL = `https://portal.onefitnessworkout.com/login`;
function planBuyUrl(e) {
  return `${PORTAL_LOGIN_URL}?plan=${encodeURIComponent(e)}&redirect=memberships`;
}
var PHONE_DISPLAY = `(818) 223-7001`,
  PHONE_TEL = `tel:+18182237001`;
function BookAssessmentButton() {
  let [e, t] = useState(!1),
    n = useRef(null);
  return (
    <>
      <button
        ref={n}
        className={`btn btn-neon`}
        type={`button`}
        aria-haspopup={`dialog`}
        aria-expanded={e}
        onClick={() => t(!0)}
      >
        Book Free Assessment
      </button>
      {e ? (
        <AssessmentDialog
          onClose={() => {
            (t(!1), n.current?.focus());
          }}
        />
      ) : null}
    </>
  );
}
function AssessmentDialog({ onClose: e }) {
  let t = useId(),
    n = useRef(null),
    r = useRef(null);
  return (
    useEffect(() => {
      let t = document.body.style.overflow;
      function i(t) {
        if (t.key === `Escape`) {
          (t.preventDefault(), e());
          return;
        }
        if (t.key !== `Tab` || !n.current) return;
        let r = n.current.querySelectorAll(`a[href], button:not([disabled])`);
        if (r.length === 0) return;
        let i = r[0],
          a = r[r.length - 1];
        t.shiftKey && document.activeElement === i
          ? (t.preventDefault(), a.focus())
          : !t.shiftKey &&
            document.activeElement === a &&
            (t.preventDefault(), i.focus());
      }
      return (
        (document.body.style.overflow = `hidden`),
        r.current?.focus(),
        document.addEventListener(`keydown`, i),
        () => {
          ((document.body.style.overflow = t),
            document.removeEventListener(`keydown`, i));
        }
      );
    }, [e]),
    (
      <div className={`contact-overlay`} onClick={e}>
        <div
          ref={n}
          className={`contact-dialog`}
          role={`dialog`}
          aria-modal={`true`}
          aria-labelledby={t}
          onClick={(e) => e.stopPropagation()}
        >
          <div className={`contact-dialog-head`}>
            <div>
              <div className={`sec-eyebrow`}>ONE Fitness | Coaching App</div>
              <h2 id={t}>Book Your Free Assessment</h2>
            </div>
            <button
              ref={r}
              className={`contact-close`}
              type={`button`}
              aria-label={`Close free assessment options`}
              onClick={e}
            >
              <X size={18} />
            </button>
          </div>
          <p className={`contact-copy`}>
            Every new client's first session is free. Call, email, or create a
            portal account and we will help you get started.
          </p>
          <div className={`contact-options`}>
            <a className={`contact-option`} href={PHONE_TEL}>
              <span className={`contact-option-icon`}>
                <Phone size={18} />
              </span>
              <span>
                <strong>Call {PHONE_DISPLAY}</strong>
                <em>Opens your phone app</em>
              </span>
            </a>
            <a
              className={`contact-option`}
              href={`mailto:info@onefitnessworkout.com?subject=Free%20Assessment%20Request`}
            >
              <span className={`contact-option-icon`}>
                <Mail size={18} />
              </span>
              <span>
                <strong>Email info@onefitnessworkout.com</strong>
                <em>Free Assessment Request</em>
              </span>
            </a>
            <a
              className={`contact-option`}
              href={`https://portal.onefitnessworkout.com/login?intent=free-assessment`}
              target={`_blank`}
              rel={`noreferrer`}
            >
              <span className={`contact-option-icon`}>
                <UserPlus size={18} />
              </span>
              <span>
                <strong>Create Portal Account</strong>
                <em>Opens the web portal</em>
              </span>
            </a>
          </div>
        </div>
      </div>
    )
  );
}
function AboutSection() {
  return (
    <section className={`section`} id={`about`}>
      <div className={`assessment-callout`}>
        <div>
          <div className={`sec-eyebrow`}>First Session Free</div>
          <h2 className={`sec-title`}>
            Every new client's first session is free.
          </h2>
          <p>
            Start with a free assessment, then train on a schedule that fits
            your week with any coach or studio.
          </p>
        </div>
        <BookAssessmentButton />
      </div>
      <div className={`about-grid`}>
        <article className={`about-card`}>
          <div className={`sec-eyebrow`}>Welcome to the Pack</div>
          <p>
            Let's be real. Most people don't quit because they're lazy. They
            quit because training is hard. And it's even harder to keep going
            when it isn't working.
          </p>
          <p>
            <strong>ONE Fitness | Coaching App</strong> is built to give you
            everything that support looks like—in-person and online coaching,
            programming, logging, nutrition, sleep, and stress tracking. Coaches
            set their own hours and take up to four clients at a time in
            Semi-Private Coaching.
          </p>
          <p>
            EnrichFit Gym in Burbank, CA is home base. Sessions also run
            outdoors. Clients buy sessions once and use them with any coach or
            studio in the app.
          </p>
          <p className={`strong`}>
            Life's too short to pay too much for coaching. Quality coaching here
            is welcoming, accessible, and built around your schedule, so staying
            consistent feels easy.
          </p>
        </article>
        <article className={`about-card about-side`}>
          <div className={`sec-eyebrow`}>How booking works</div>
          <h3>Any coach. Any studio.</h3>
          <ul>
            <li>Clients are never assigned to a specific coach.</li>
            <li>Buy sessions once, then book anywhere in the app.</li>
            <li>Semi-Private Coaching stays capped at 4 clients.</li>
            <li>One active challenge at a time.</li>
            <li>Same login on iOS and the web portal.</li>
          </ul>
        </article>
      </div>
    </section>
  );
}
var PLANS = [
    {
      id: `spm-8`,
      slug: `semi-private-monthly-8`,
      category: `monthly`,
      name: `8 Sessions/mo`,
      detail: `Semi-Private Coaching · Monthly`,
      price: `$280/mo`,
      perSession: `$35.00/sess`,
    },
    {
      id: `spm-10`,
      slug: `semi-private-monthly-10`,
      category: `monthly`,
      name: `10 Sessions/mo`,
      detail: `Semi-Private Coaching · Monthly`,
      price: `$325/mo`,
      perSession: `$32.50/sess`,
    },
    {
      id: `spm-12`,
      slug: `semi-private-monthly-12`,
      category: `monthly`,
      name: `12 Sessions/mo`,
      detail: `Semi-Private Coaching · Monthly`,
      price: `$348/mo`,
      perSession: `$29.00/sess`,
    },
    {
      id: `spm-16`,
      slug: `semi-private-monthly-16`,
      category: `monthly`,
      name: `16 Sessions/mo`,
      detail: `Semi-Private Coaching · Monthly`,
      price: `$432/mo`,
      perSession: `$27.00/sess`,
    },
    {
      id: `spm-20`,
      slug: `semi-private-monthly-20`,
      category: `monthly`,
      name: `20 Sessions/mo`,
      detail: `Semi-Private Coaching · Monthly`,
      price: `$480/mo`,
      perSession: `$24.00/sess`,
      highlight: !0,
    },
    {
      id: `spp-8`,
      slug: `semi-private-package-8`,
      category: `packages`,
      name: `8 Sessions`,
      detail: `Semi-Private Coaching · One-Time`,
      price: `$360`,
      perSession: `$45.00/sess`,
    },
    {
      id: `spp-10`,
      slug: `semi-private-package-10`,
      category: `packages`,
      name: `10 Sessions`,
      detail: `Semi-Private Coaching · One-Time`,
      price: `$440`,
      perSession: `$44.00/sess`,
    },
    {
      id: `spp-16`,
      slug: `semi-private-package-16`,
      category: `packages`,
      name: `16 Sessions`,
      detail: `Semi-Private Coaching · One-Time`,
      price: `$672`,
      perSession: `$42.00/sess`,
    },
    {
      id: `spp-20`,
      slug: `semi-private-package-20`,
      category: `packages`,
      name: `20 Sessions`,
      detail: `Semi-Private Coaching · One-Time`,
      price: `$800`,
      perSession: `$40.00/sess`,
    },
    {
      id: `spp-50`,
      slug: `semi-private-package-50`,
      category: `packages`,
      name: `50 Sessions`,
      detail: `Semi-Private Coaching · One-Time`,
      price: `$1,700`,
      perSession: `$34.00/sess`,
      highlight: !0,
    },
    {
      id: `ooo-8`,
      slug: `one-on-one-8`,
      category: `one-on-one`,
      name: `8 Sessions`,
      detail: `One-on-One Personal Training`,
      price: `$760`,
      perSession: `$95.00/sess`,
    },
    {
      id: `ooo-20`,
      slug: `one-on-one-20`,
      category: `one-on-one`,
      name: `20 Sessions`,
      detail: `One-on-One Personal Training`,
      price: `$1,540`,
      perSession: `$77.00/sess`,
    },
    {
      id: `ooo-36`,
      slug: `one-on-one-36`,
      category: `one-on-one`,
      name: `36 Sessions`,
      detail: `One-on-One Personal Training`,
      price: `$2,700`,
      perSession: `$75.00/sess`,
      highlight: !0,
    },
    {
      id: `prog-workout`,
      slug: `personalized-workout-program`,
      category: `programs`,
      name: `Personalized Workout Program`,
      detail: `Digital Programs · Monthly`,
      price: `$70/mo`,
    },
    {
      id: `prog-nutrition`,
      slug: `nutrition-program`,
      category: `programs`,
      name: `Nutrition Program`,
      detail: `Digital Programs · Monthly`,
      price: `$30/mo`,
    },
  ],
  PLAN_FILTERS = [
    {
      id: `all`,
      label: `All 15 Plans`,
    },
    {
      id: `monthly`,
      label: `Semi-Private Monthly`,
    },
    {
      id: `packages`,
      label: `Semi-Private Packages`,
    },
    {
      id: `one-on-one`,
      label: `One-on-One`,
    },
    {
      id: `programs`,
      label: `Digital Programs`,
    },
  ],
  COACHING_STYLES = [
    {
      id: `semi`,
      name: `Semi-Private Coaching`,
      accent: `green`,
      setting: `Indoor · Cap of 4`,
      summary: `Up to 4 clients per coach, with a personal program in a small group.`,
      detail: `Semi-Private Coaching keeps the floor small so every client gets coached. Buy sessions once and book with any coach or studio in the app.`,
    },
    {
      id: `one`,
      name: `One-on-One Personal Training`,
      accent: `neon`,
      setting: `Indoor · Private`,
      summary: `Private coaching built around your goals, history, and schedule.`,
      detail: `One-on-One Personal Training is a dedicated hour with a coach. Sessions stay in the same wallet, so you can mix private and Semi-Private Coaching as you train.`,
    },
    {
      id: `boxing`,
      name: `Boxing`,
      accent: `coral`,
      setting: `Indoor`,
      summary: `Pads, footwork, and conditioning with coached rounds.`,
      detail: `Boxing sessions build timing, power, and engine work. Book an open boxing block with any coach who is on the floor that day.`,
    },
    {
      id: `hiit`,
      name: `Outdoor HIIT`,
      accent: `amber`,
      setting: `Outdoor`,
      summary: `Signature full-body circuits that mix strength, mobility, and engine.`,
      detail: `Outdoor HIIT is coached outside with stations you can rotate through. Same session wallet, same app booking, any coach on the outdoor schedule.`,
    },
    {
      id: `hike`,
      name: `Hike`,
      accent: `green`,
      setting: `Outdoor`,
      summary: `Coached outdoor miles for engine, legs, and consistency.`,
      detail: `Hike sessions get the pack moving outside Burbank. Book the open hike with whichever coach is leading that day.`,
    },
    {
      id: `stretch`,
      name: `Stretch`,
      accent: `blue`,
      setting: `Indoor & outdoor`,
      summary: `Guided mobility so lifting days stay recoverable.`,
      detail: `Stretch sessions open range of motion and keep training sustainable. Use a session with any coach offering stretch on the calendar.`,
    },
    {
      id: `stick`,
      name: `Stick Mobility`,
      accent: `amber`,
      setting: `Indoor`,
      summary: `Joint control and positions that carry into every lift.`,
      detail: `Stick Mobility work trains shoulders, hips, and spine with coached positions. Book it like any other session in the app.`,
    },
    {
      id: `yoga`,
      name: `Yoga`,
      accent: `blue`,
      setting: `Indoor & outdoor`,
      summary: `Breath, balance, and recovery alongside strength work.`,
      detail: `Yoga sessions support the rest of the week. Clients book an open class with any coach, with no assigned coach lock-in.`,
    },
  ],
  COACHES = [
    {
      id: `chris`,
      name: `Coach Chris`,
      focus: `Strength & Stretch`,
      accent: `neon`,
      bio: `Public coaching profile. Strengthening and stretching, with Semi-Private Coaching capped at 4 and One-on-One Personal Training available across the app.`,
    },
    {
      id: `nico`,
      name: `Coach Nico`,
      focus: `Strength & Athleticism`,
      accent: `green`,
      bio: `Public coaching profile. Science-based strength and bodyweight work for clients who want to get stronger and move better.`,
    },
    {
      id: `will`,
      name: `Coach Will`,
      focus: `Personal Training & Boxing`,
      accent: `coral`,
      bio: `Public coaching profile. Personal training and boxing, with outdoor work folded into the same book-anywhere calendar.`,
    },
    {
      id: `minilik`,
      name: `Coach Minilik`,
      focus: `Personal Training`,
      accent: `blue`,
      bio: `Public coaching profile. One-on-One Personal Training and Semi-Private Coaching for clients building strength and consistency.`,
    },
    {
      id: `jesse`,
      name: `Coach Jesse`,
      focus: `Outdoor Coaching`,
      accent: `amber`,
      bio: `Public coaching profile. Outdoor sessions for clients who want coached miles, hills, and engine work alongside gym training.`,
    },
  ];
function CoachesSection() {
  let [e, t] = useState(COACHES[0].id),
    n = COACHES.find((t) => t.id === e) ?? COACHES[0];
  return (
    <section className={`section`} id={`coaches`}>
      <div className={`sec-head`}>
        <div>
          <div className={`sec-eyebrow`}>Coaches</div>
          <h2 className={`sec-title`}>Book the coach who is free.</h2>
        </div>
        <p className={`sec-sub`}>
          Public coach names only. Clients buy sessions once and can train with
          any coach or studio.
        </p>
      </div>
      <div className={`coach-grid`}>
        {COACHES.map((n) => (
          <button
            key={n.id}
            type={`button`}
            className={`coach-card ${e === n.id ? `active` : ``}`}
            onClick={() => t(n.id)}
          >
            <span className={`coach-avatar accent-${n.accent}`}>
              {n.name.replace(`Coach `, ``)[0]}
            </span>
            <strong>{n.name}</strong>
            <span>{n.focus}</span>
          </button>
        ))}
      </div>
      <article className={`coach-detail`}>
        <div>
          <div className={`sec-eyebrow`}>{n.focus}</div>
          <h3>{n.name}</h3>
          <p>{n.bio}</p>
        </div>
        <a
          className={`btn btn-neon`}
          href={PORTAL_LOGIN_URL}
          target={`_blank`}
          rel={`noreferrer`}
        >
          Book in the Portal
        </a>
      </article>
    </section>
  );
}
function CoachingStylesSection() {
  let [e, t] = useState(COACHING_STYLES[0].id),
    n = COACHING_STYLES.find((t) => t.id === e) ?? COACHING_STYLES[0];
  return (
    <section className={`section`} id={`coaching-styles`}>
      <div className={`sec-head`}>
        <div>
          <div className={`sec-eyebrow`}>Coaching Styles</div>
          <h2 className={`sec-title`}>Train the way that fits this week.</h2>
        </div>
        <p className={`sec-sub`}>
          Semi-Private Coaching, One-on-One Personal Training, and the outdoor
          and studio disciplines all draw from the same session wallet.
        </p>
      </div>
      <div className={`style-grid`}>
        {COACHING_STYLES.map((n) => (
          <button
            key={n.id}
            type={`button`}
            className={`style-card ${e === n.id ? `active` : ``}`}
            onClick={() => t(n.id)}
          >
            <span className={`dot dot-${n.accent}`} />
            <strong>{n.name}</strong>
            <span>{n.setting}</span>
            <p>{n.summary}</p>
          </button>
        ))}
      </div>
      <div className={`style-detail accent-${n.accent}`}>
        <div>
          <div className={`sec-eyebrow`}>{n.setting}</div>
          <h3>{n.name}</h3>
          <p>{n.detail}</p>
        </div>
      </div>
    </section>
  );
}
function DownloadSection() {
  return (
    <section className={`section`} id={`download`}>
      <div className={`download-card`}>
        <div className={`sec-eyebrow`}>It's Better in the App</div>
        <h2>Train on iOS or Web.</h2>
        <p>
          Instant sync between your phone on ONE Fitness | Coaching App and your
          desktop portal.
        </p>
        <div className={`download-actions`}>
          <a
            className={`badge-app`}
            href={APP_STORE_URL}
            target={`_blank`}
            rel={`noreferrer`}
          >
            <AppleLogo />
            Download on the App Store
          </a>
          <span className={`badge-app muted`} aria-disabled={`true`}>
            Google Play — Coming Soon
          </span>
          <a
            className={`btn btn-neon`}
            href={PORTAL_LOGIN_URL}
            target={`_blank`}
            rel={`noreferrer`}
          >
            Log In to Web Portal
          </a>
        </div>
      </div>
    </section>
  );
}
function AppleLogo() {
  return (
    <svg
      width={`16`}
      height={`16`}
      viewBox={`0 0 24 24`}
      aria-hidden={`true`}
      fill={`currentColor`}
    >
      <path
        d={`M18.71 19.5c-.83 1.24-1.71 2.45-3.05 2.47-1.34.03-1.77-.79-3.29-.79-1.53 0-2 .77-3.27.82-1.31.05-2.3-1.32-3.14-2.53C4.25 17 2.94 12.45 4.7 9.39c.87-1.52 2.43-2.48 4.12-2.51 1.28-.02 2.5.87 3.29.87.78 0 2.26-1.07 3.81-.91.65.03 2.47.26 3.64 1.98-.09.06-2.17 1.28-2.15 3.81.03 3.02 2.65 4.03 2.68 4.04-.03.07-.42 1.44-1.38 2.83M15.97 6.33c.64-.78 1.08-1.86.96-2.94-.93.04-2.06.62-2.72 1.4-.58.68-1.1 1.79-.96 2.84 1.04.08 2.09-.52 2.72-1.3z`}
      />
    </svg>
  );
}
function SiteFooter() {
  return (
    <footer className={`site-footer`}>
      <span>
        <strong>ONE Fitness | Coaching App</strong> · One body, One life.
      </span>
      <span className={`footer-links`}>
        <span>EnrichFit Gym, Burbank, CA</span>
        <a href={`#privacy`}>Privacy Policy</a>
        <a href={`#terms`}>Terms & Conditions</a>
        <a href={`#cancellation`}>Cancellation Policy</a>
        <a
          href={`https://www.instagram.com/onefitness.workout/`}
          target={`_blank`}
          rel={`noreferrer`}
        >
          @onefitness.workout
        </a>
        <a
          href={`https://onefitnessworkout.com`}
          target={`_blank`}
          rel={`noreferrer`}
        >
          onefitnessworkout.com
        </a>
        <a
          href={`https://portal.onefitnessworkout.com`}
          target={`_blank`}
          rel={`noreferrer`}
        >
          portal.onefitnessworkout.com
        </a>
      </span>
    </footer>
  );
}
function createSpring() {
  return {
    value: 0,
    velocity: 0,
    target: 0,
  };
}
function stepSpring(e, t) {
  let n = -168 * (e.value - e.target),
    r = -20 * e.velocity;
  ((e.velocity += (n + r) * t),
    (e.value += e.velocity * t),
    Math.abs(e.target - e.value) < 0.01 &&
      Math.abs(e.velocity) < 0.01 &&
      ((e.value = e.target), (e.velocity = 0)));
}
function clamp(e, t) {
  return Math.max(-t, Math.min(t, e));
}
function canUseMagnetic() {
  return (
    window.matchMedia(`(hover: hover) and (pointer: fine)`).matches &&
    !window.matchMedia(`(prefers-reduced-motion: reduce)`).matches
  );
}
function MagneticPortalLink({ href: e, children: t }) {
  let n = useRef(null),
    r = useRef(null),
    i = useRef(null);
  return (
    useEffect(() => {
      let e = n.current,
        t = r.current,
        a = i.current;
      if (!e || !t || !a) return;
      let o = {
          x: createSpring(),
          y: createSpring(),
          rx: createSpring(),
          ry: createSpring(),
          lx: createSpring(),
          ly: createSpring(),
          lz: createSpring(),
        },
        s = 0,
        c = 0,
        l = () => {
          ((t.style.transform = `translate3d(${o.x.value}px, ${o.y.value}px, 0) rotateX(${o.rx.value}deg) rotateY(${o.ry.value}deg)`),
            (a.style.transform = `translate3d(${o.lx.value}px, ${o.ly.value}px, ${o.lz.value}px)`));
        },
        u = (e) => {
          let t = Math.min(0.032, (e - c) / 1e3 || 0.016);
          c = e;
          let n = !1;
          for (let e of Object.values(o))
            (stepSpring(e, t),
              (e.value !== e.target || e.velocity !== 0) && (n = !0));
          (l(), (s = n ? requestAnimationFrame(u) : 0));
        },
        d = () => {
          s ||= ((c = performance.now()), requestAnimationFrame(u));
        },
        f = () => {
          for (let e of Object.values(o)) e.target = 0;
          d();
        },
        p = (t) => {
          if (!canUseMagnetic()) return;
          let n = e.getBoundingClientRect(),
            r = t.clientX - (n.left + n.width / 2),
            i = t.clientY - (n.top + n.height / 2),
            a = clamp(r / (n.width / 2), 1),
            s = clamp(i / (n.height / 2), 1);
          ((o.x.target = a * 12),
            (o.y.target = s * 8),
            (o.ry.target = a * 10),
            (o.rx.target = -s * 10),
            (o.lx.target = a * 8),
            (o.ly.target = s * 5),
            (o.lz.target = 16),
            d());
        },
        m = () => f(),
        h = () => f(),
        g = window.matchMedia(`(prefers-reduced-motion: reduce)`),
        _ = window.matchMedia(`(hover: hover) and (pointer: fine)`),
        v = () => {
          canUseMagnetic() ||
            (f(), (t.style.transform = ``), (a.style.transform = ``));
        };
      return (
        e.addEventListener(`pointermove`, p),
        e.addEventListener(`pointerleave`, m),
        t.addEventListener(`blur`, h),
        g.addEventListener(`change`, v),
        _.addEventListener(`change`, v),
        () => {
          (e.removeEventListener(`pointermove`, p),
            e.removeEventListener(`pointerleave`, m),
            t.removeEventListener(`blur`, h),
            g.removeEventListener(`change`, v),
            _.removeEventListener(`change`, v),
            s && cancelAnimationFrame(s),
            (t.style.transform = ``),
            (a.style.transform = ``));
        }
      );
    }, []),
    (
      <span className={`magnetic-zone`} ref={n}>
        <a
          ref={r}
          className={`btn btn-neon magnetic-btn`}
          href={e}
          target={`_blank`}
          rel={`noreferrer`}
        >
          <span className={`magnetic-label`} ref={i}>
            {t}
          </span>
        </a>
      </span>
    )
  );
}
function HeroSection() {
  let [contactOpen, setContactOpen] = useState(!1),
    [downloadOpen, setDownloadOpen] = useState(!1),
    contactButtonRef = useRef(null),
    downloadButtonRef = useRef(null),
    videoRef = useRef(null);
  return (
    useEffect(() => {
      let video = videoRef.current;
      if (!video) return;
      let motion = window.matchMedia(`(prefers-reduced-motion: reduce)`),
        syncPlayback = () => {
          motion.matches
            ? video.pause()
            : video.play().catch(() => {
                video.pause();
              });
        };
      return (
        syncPlayback(),
        motion.addEventListener(`change`, syncPlayback),
        () => motion.removeEventListener(`change`, syncPlayback)
      );
    }, []),
    (
      <section className={`hero`} id={`hero`}>
        <div className={`pill`}>
          <span className={`dot dot-white`} />
          Full Coach & Client Web Portal · iOS App Live
        </div>
        <div className={`hero-title-wrap`}>
          <video
            ref={videoRef}
            className={`hero-video`}
            autoPlay={!0}
            muted={!0}
            loop={!0}
            playsInline={!0}
            poster={`/hero-enrichfit-poster.jpg`}
            preload={`metadata`}
            aria-hidden={`true`}
            tabIndex={-1}
          >
            <source src={`/hero-enrichfit-landscape.mp4`} type={`video/mp4`} />
          </video>
          <span className={`hero-video-fade`} aria-hidden={`true`} />
          <span className={`hero-video-bookends`} aria-hidden={`true`} />
          <h1>
            ONE BODY.
            <br />
            ONE LIFE.
          </h1>
        </div>
        <p>
          Welcome to the ONE community that cares about your fitness journey.
          Life's too short to overpay for quality coaching.
        </p>
        <div className={`hero-ctas`}>
          <MagneticPortalLink href={PORTAL_LOGIN_URL}>
            Sign in / Create Portal
            <ArrowRight size={16} />
          </MagneticPortalLink>
          <button
            ref={downloadButtonRef}
            className={`btn btn-ghost`}
            type={`button`}
            aria-haspopup={`dialog`}
            aria-expanded={downloadOpen}
            onClick={() => {
              setContactOpen(!1);
              setDownloadOpen(!0);
            }}
          >
            Download
          </button>
          <button
            ref={contactButtonRef}
            className={`btn btn-ghost`}
            type={`button`}
            aria-haspopup={`dialog`}
            aria-expanded={contactOpen}
            onClick={() => {
              setDownloadOpen(!1);
              setContactOpen(!0);
            }}
          >
            Contact
          </button>
        </div>
        {downloadOpen ? (
          <DownloadDialog
            onClose={() => {
              setDownloadOpen(!1);
              downloadButtonRef.current?.focus();
            }}
          />
        ) : null}
        {contactOpen ? (
          <ContactDialog
            onClose={() => {
              setContactOpen(!1);
              contactButtonRef.current?.focus();
            }}
          />
        ) : null}
      </section>
    )
  );
}
function StoreBadge({ store }) {
  if (store === `google-play`) {
    return (
      <span className={`store-badge store-badge-google`} aria-hidden={`true`}>
        <svg viewBox={`0 0 24 24`} width={`22`} height={`22`}>
          <path
            fill={`currentColor`}
            d={`M3.6 2.3c-.3.2-.6.6-.6 1.1v17.2c0 .5.3.9.6 1.1l9.7-9.7L3.6 2.3zm11.1 8.4 2.5-2.5-11-6.3 8.5 8.8zm3.7-2.1-2.8 2.8 2.8 2.8 3.2-1.8c.9-.5.9-1.8 0-2.3l-3.2-1.5zM6.2 21.9l11-6.3-2.5-2.5-8.5 8.8z`}
          />
        </svg>
        <span>
          <small>GET IT ON</small>
          <strong>Google Play</strong>
        </span>
      </span>
    );
  }
  return (
    <span className={`store-badge store-badge-apple`} aria-hidden={`true`}>
      <svg viewBox={`0 0 24 24`} width={`22`} height={`22`}>
        <path
          fill={`currentColor`}
          d={`M18.71 19.5c-.83 1.24-1.71 2.45-3.05 2.47-1.34.03-1.77-.79-3.29-.79-1.53 0-2 .77-3.27.82-1.31.05-2.3-1.32-3.14-2.53C4.25 17 2.94 12.45 4.7 9.39c.87-1.52 2.43-2.48 4.12-2.51 1.28-.02 2.5.87 3.29.87.78 0 2.26-1.07 3.81-.91.65.03 2.47.26 3.64 1.98-.09.06-2.17 1.28-2.15 3.81.03 3.02 2.65 4.03 2.68 4.04-.03.07-.42 1.44-1.38 2.83M15.97 6.33c.64-.78 1.08-1.86.96-2.94-.93.04-2.06.62-2.72 1.4-.58.68-1.1 1.79-.96 2.84 1.04.08 2.09-.52 2.72-1.3z`}
        />
      </svg>
      <span>
        <small>Download on the</small>
        <strong>App Store</strong>
      </span>
    </span>
  );
}
function DownloadDialog({ onClose: e }) {
  let t = useId(),
    n = useRef(null),
    r = useRef(null);
  let options = getDownloadOptions();
  return (
    useEffect(() => {
      let t = document.body.style.overflow;
      function i(t) {
        if (t.key === `Escape`) {
          (t.preventDefault(), e());
          return;
        }
        if (t.key !== `Tab` || !n.current) return;
        let r = n.current.querySelectorAll(`a[href], button:not([disabled])`);
        if (r.length === 0) return;
        let i = r[0],
          a = r[r.length - 1];
        t.shiftKey && document.activeElement === i
          ? (t.preventDefault(), a.focus())
          : !t.shiftKey &&
            document.activeElement === a &&
            (t.preventDefault(), i.focus());
      }
      return (
        (document.body.style.overflow = `hidden`),
        r.current?.focus(),
        document.addEventListener(`keydown`, i),
        () => {
          ((document.body.style.overflow = t),
            document.removeEventListener(`keydown`, i));
        }
      );
    }, [e]),
    (
      <div className={`contact-overlay`} onClick={e}>
        <div
          ref={n}
          className={`contact-dialog download-dialog`}
          role={`dialog`}
          aria-modal={`true`}
          aria-labelledby={t}
          onClick={(e) => e.stopPropagation()}
        >
          <div className={`contact-dialog-head`}>
            <div>
              <div className={`sec-eyebrow`}>ONE Fitness | Coaching App</div>
              <h2 id={t}>Download</h2>
            </div>
            <button
              ref={r}
              className={`contact-close`}
              type={`button`}
              aria-label={`Close download options`}
              onClick={e}
            >
              <X size={18} />
            </button>
          </div>
          <p className={`contact-copy`}>
            Get the iOS app. The listing opens in a new tab.
          </p>
          <div className={`contact-options download-store-options`}>
            {options.map((option) => (
              <a
                key={option.id}
                className={`contact-option download-store-option`}
                href={option.href}
                target={`_blank`}
                rel={`noreferrer`}
                aria-label={`${option.label} (opens in a new tab)`}
              >
                <StoreBadge store={option.store} />
              </a>
            ))}
          </div>
        </div>
      </div>
    )
  );
}
function ContactDialog({ onClose: e }) {
  let t = useId(),
    n = useRef(null),
    r = useRef(null);
  return (
    useEffect(() => {
      let t = document.body.style.overflow;
      function i(t) {
        if (t.key === `Escape`) {
          (t.preventDefault(), e());
          return;
        }
        if (t.key !== `Tab` || !n.current) return;
        let r = n.current.querySelectorAll(`a[href], button:not([disabled])`);
        if (r.length === 0) return;
        let i = r[0],
          a = r[r.length - 1];
        t.shiftKey && document.activeElement === i
          ? (t.preventDefault(), a.focus())
          : !t.shiftKey &&
            document.activeElement === a &&
            (t.preventDefault(), i.focus());
      }
      return (
        (document.body.style.overflow = `hidden`),
        r.current?.focus(),
        document.addEventListener(`keydown`, i),
        () => {
          ((document.body.style.overflow = t),
            document.removeEventListener(`keydown`, i));
        }
      );
    }, [e]),
    (
      <div className={`contact-overlay`} onClick={e}>
        <div
          ref={n}
          className={`contact-dialog`}
          role={`dialog`}
          aria-modal={`true`}
          aria-labelledby={t}
          onClick={(e) => e.stopPropagation()}
        >
          <div className={`contact-dialog-head`}>
            <div>
              <div className={`sec-eyebrow`}>ONE Fitness | Coaching App</div>
              <h2 id={t}>Contact</h2>
            </div>
            <button
              ref={r}
              className={`contact-close`}
              type={`button`}
              aria-label={`Close contact options`}
              onClick={e}
            >
              <X size={18} />
            </button>
          </div>
          <p className={`contact-copy`}>
            Call or email the gym. Both options open on this device.
          </p>
          <div className={`contact-options`}>
            <a className={`contact-option`} href={PHONE_TEL}>
              <span className={`contact-option-icon`}>
                <Phone size={18} />
              </span>
              <span>
                <strong>Call {PHONE_DISPLAY}</strong>
                <em>Opens your phone app</em>
              </span>
            </a>
            <a
              className={`contact-option`}
              href={`mailto:info@onefitnessworkout.com`}
            >
              <span className={`contact-option-icon`}>
                <Mail size={18} />
              </span>
              <span>
                <strong>
                  Email{" "}
                  <span className={`contact-email`}>
                    info@onefitnessworkout.com
                  </span>
                </strong>
                <em>Opens your email app</em>
              </span>
            </a>
          </div>
        </div>
      </div>
    )
  );
}
var NAV_LINKS = [
  {
    href: `#about`,
    label: `About`,
  },
  {
    href: `#coaching-styles`,
    label: `Coaching Styles`,
  },
  {
    href: `#pricing`,
    label: `Pricing`,
  },
  {
    href: `#portal`,
    label: `Web Portal`,
  },
  {
    href: `#coaches`,
    label: `Coaches`,
  },
];
function SiteHeader() {
  let [e, t] = useState(!1),
    [n, r] = useState(!1);
  return (
    useEffect(() => {
      let e = () => r(window.scrollY > 8);
      return (
        e(),
        window.addEventListener(`scroll`, e, {
          passive: !0,
        }),
        () => window.removeEventListener(`scroll`, e)
      );
    }, []),
    useEffect(
      () => (
        (document.body.style.overflow = e ? `hidden` : ``),
        () => {
          document.body.style.overflow = ``;
        }
      ),
      [e],
    ),
    (
      <header className={`nav ${n ? `nav-scrolled` : ``}`}>
        <div className={`nav-inner`}>
          <a className={`brand-lockup`} href={`#hero`} onClick={() => t(!1)}>
            <img className={`brand-logo`} src={`/app-icon.png`} alt={``} />
            <span className={`brand-name`}>
              ONE Fitness <span className={`brand-sub`}>| Coaching App</span>
            </span>
          </a>
          <nav className={`nav-links`} aria-label={`Primary`}>
            {NAV_LINKS.map((e) => (
              <a key={e.href} href={e.href}>
                {e.label}
              </a>
            ))}
          </nav>
          <div className={`nav-actions`}>
            <a
              className={`btn btn-ghost btn-sm`}
              href={APP_STORE_URL}
              target={`_blank`}
              rel={`noreferrer`}
            >
              Download iOS App
            </a>
            <a
              className={`btn btn-neon btn-sm`}
              href={PORTAL_LOGIN_URL}
              target={`_blank`}
              rel={`noreferrer`}
            >
              Open Web Portal
              <ArrowRight size={15} />
            </a>
            <button
              className={`nav-toggle`}
              type={`button`}
              aria-expanded={e}
              aria-controls={`mobile-menu`}
              aria-label={e ? `Close menu` : `Open menu`}
              onClick={() => t((e) => !e)}
            >
              {e ? <X size={20} /> : <Menu size={20} />}
            </button>
          </div>
        </div>
        {e ? (
          <div className={`mobile-menu`} id={`mobile-menu`}>
            {NAV_LINKS.map((e) => (
              <a key={e.href} href={e.href} onClick={() => t(!1)}>
                {e.label}
              </a>
            ))}
            <a
              className={`btn btn-ghost`}
              href={APP_STORE_URL}
              target={`_blank`}
              rel={`noreferrer`}
            >
              Download iOS App
            </a>
            <a
              className={`btn btn-neon`}
              href={PORTAL_LOGIN_URL}
              target={`_blank`}
              rel={`noreferrer`}
            >
              Open Web Portal
              <ArrowRight size={16} />
            </a>
          </div>
        ) : null}
      </header>
    )
  );
}
var PLATFORM_FEATURES = [
  {
    icon: CalendarDays,
    color: `var(--green)`,
    title: `Book Any Coach or Studio`,
    body: `Clients are never locked to one coach. Buy sessions once and book Semi-Private Coaching, One-on-One Personal Training, or outdoor sessions across the network.`,
  },
  {
    icon: MessageCircle,
    color: `var(--blue)`,
    title: `Real-Time Chat & Squads`,
    body: `Message any coach directly, drop form checks, get instant schedule updates, and stay connected with your squad.`,
  },
  {
    icon: CreditCard,
    color: `#fff`,
    title: `Instant Purchase & Access`,
    body: `Buy monthly memberships, flexible session packs, workout blueprints, or nutrition programs securely via card or ACH.`,
  },
  {
    icon: Share2,
    color: `var(--amber)`,
    title: `Share, Track & Compete`,
    body: `Share workout cards and coach profiles, log canonical weights and macros, earn merit badges, and join 1 focused challenge at a time.`,
  },
];
function PlatformSection() {
  return (
    <section className={`section`} id={`platform`}>
      <div className={`sec-head`}>
        <div>
          <div className={`sec-eyebrow`}>One Platform · Zero Friction</div>
          <h2 className={`sec-title`}>
            Everything the app does. Right in your browser.
          </h2>
        </div>
        <p className={`sec-sub`}>
          Coaches manage schedules, programs, payroll, and client chats; clients
          book, pay, log, and share—with identical speed on desktop and iOS.
        </p>
      </div>
      <div className={`bento-4`}>
        {PLATFORM_FEATURES.map((e) => {
          let Icon = e.icon;
          return (
            <article key={e.title} className={`bento-card`}>
              <div
                className={`bento-icon`}
                style={{
                  color: e.color,
                }}
              >
                <Icon size={18} />
              </div>
              <h3>{e.title}</h3>
              <p>{e.body}</p>
            </article>
          );
        })}
      </div>
    </section>
  );
}
var POLICIES = {
  cancellation: {
    id: `cancellation`,
    title: `Cancellation Policy`,
    effective: `Effective 18 November 2026`,
    intro: [
      `This Cancellation Policy is part of the official Terms & Conditions of One Fitness Workout d/b/a ONE Fitness | Coaching App ("ONE Fitness," "we," "us"), Sections 16 and 17.`,
    ],
    sections: [
      {
        heading: `Cancel or reschedule`,
        paragraphs: [
          `Cancel or reschedule at least 12 hours before your session at no charge.`,
          `A booking does not use a session; a session is used only when you check in or your coach marks a no-show.`,
        ],
      },
      {
        heading: `Late cancellation and no-shows`,
        paragraphs: [
          `Cancelling within 12 hours is a $15 fee. Cancelling within 4 hours is a $25 fee. Both are charges only — the session goes back to your balance right away.`,
          `A no-show marked by your coach uses the session and may include the $25 fee.`,
        ],
      },
      {
        heading: `Packages, memberships, and payments`,
        paragraphs: [
          `Packages do not auto-renew. Memberships renew monthly and can be cancelled any time from Access Hub or by contacting info@onefitnessworkout.com, taking effect at the end of the current billing period.`,
          `Payments are non-refundable except where required by law or approved by ONE Fitness in writing.`,
        ],
      },
    ],
  },
  privacy: {
    id: `privacy`,
    title: `Privacy Policy`,
    effective: `Effective 21 November 2026`,
    intro: [
      `One Fitness Workout d/b/a ONE Fitness | Coaching App ("ONE Fitness," "we," "us"), Los Angeles area, provides this Privacy Policy for ONE Fitness | Coaching App.`,
    ],
    sections: [
      {
        heading: `1. Information We Collect`,
        paragraphs: [
          `We collect contact information you provide, including your name, email address, and phone number.`,
          `We collect account, booking, and payment history. Payments are processed by payment providers. We do not store full card numbers.`,
          `We may collect optional intake fitness and wellness notes that you choose to share for coaching.`,
          `If you connect Apple Health or Health Connect, we read only the stats you choose to share, and only while that connection is on. We never write back to Apple Health or Health Connect. Those shared stats never include your phone number, billing details, or legal name.`,
          `We collect basic website technical data, such as browser type, device type, and pages visited, so the site and portal can operate.`,
        ],
      },
      {
        heading: `2. How We Use Your Information`,
        paragraphs: [
          `We use your information to schedule sessions, deliver personalized training and nutrition programs, bill for services, send service notices, provide support, and meet legal and safety obligations.`,
          `We send promotional messages only if you opt in.`,
        ],
      },
      {
        heading: `3. SMS / Text Messaging`,
        paragraphs: [
          `ONE Fitness Client Alerts may send up to 8 messages per month. Message and data rates may apply. Reply STOP to opt out or HELP for help. Consent is not a condition of purchase. Carriers are not liable for delayed or undelivered messages.`,
          `No mobile information will be shared with third parties or affiliates for marketing or promotional purposes. All the above categories exclude text messaging originator opt-in data and consent; this information will not be shared with any third parties. We never sell or rent your mobile number or SMS consent to anyone, including lead generators.`,
        ],
      },
      {
        heading: `4. How We Share Information`,
        paragraphs: [
          `We do not sell personal information.`,
          `We share information with service providers who help us operate scheduling, payments, and communications; with coaches and the facility only as needed for check-in and coaching; when required for legal or safety reasons; and in a business transfer.`,
        ],
      },
      {
        heading: `5. Data Retention and Security`,
        paragraphs: [
          `We keep personal information only as long as needed for coaching, billing, legal, and accounting purposes, then delete or anonymize it.`,
          `We use reasonable administrative and technical safeguards. No method of transmission or storage is completely secure.`,
        ],
      },
      {
        heading: `6. Your Choices and Rights`,
        paragraphs: [
          `Reply STOP to opt out of texts, or use the unsubscribe link in promotional email.`,
          `You can permanently delete your account in Profile Settings → Delete Account. We may keep anonymized records required for tax and accounting.`,
          `To request access to or correction of your information, email info@onefitnessworkout.com. We respond within 45 days.`,
          `California residents may request a disclosure of personal information collected, used, and shared, as provided by California law.`,
          `We do not respond to Do Not Track signals because there is no common industry standard for them. You can still control cookies through your browser.`,
        ],
      },
      {
        heading: `7. Children`,
        paragraphs: [
          `ONE Fitness | Coaching App is not for children under 13. We do not knowingly collect personal information from children under 13.`,
          `Anyone under 18 may use the services only with parent or guardian consent.`,
        ],
      },
      {
        heading: `8. Changes`,
        paragraphs: [
          `We may update this Privacy Policy. The effective date above shows the latest version. Continued use after an update means you accept the revised policy.`,
        ],
      },
      {
        heading: `9. Contact`,
        paragraphs: [
          `ONE Fitness, 2422 W Victory Blvd, Burbank, CA 91506. Email info@onefitnessworkout.com. Call (818) 223-7001.`,
        ],
      },
    ],
  },
  terms: {
    id: `terms`,
    title: `Terms & Conditions`,
    effective: `Effective 18 November 2026`,
    intro: [
      `These Terms & Conditions govern ONE Fitness | Coaching App, operated by One Fitness Workout d/b/a ONE Fitness | Coaching App ("ONE Fitness," "we," "us").`,
    ],
    sections: [
      {
        heading: `Part A: SMS Messaging Terms`,
        paragraphs: [
          `ONE Fitness Client Alerts is our text messaging program. By opting in, you agree to receive client alerts about your account and sessions.`,
          `You can opt out at any time by replying STOP, CANCEL, END, QUIT, or UNSUBSCRIBE. Reply HELP for help.`,
          `ONE Fitness Client Alerts may send up to 8 messages per month. Message and data rates may apply. Consent is not a condition of purchase.`,
          `See the Privacy Policy for how we handle mobile information. Carriers are not liable for delayed or undelivered messages.`,
        ],
      },
      {
        heading: `Part B: Training Services Terms`,
        paragraphs: [
          `You are responsible for obtaining health and medical clearance before training. Tell your coach about injuries, conditions, or limitations that affect exercise.`,
          `Training involves risk of injury. By booking or attending a session, you assume that risk.`,
          `Before your first session, you must complete the separate Liability Waiver and Intake Form. Those documents include the release and waiver for training services.`,
          `Coaching is not medical advice, diagnosis, or treatment.`,
          `Sessions at the partner facility follow that facility's rules at 2422 W Victory Blvd, Burbank, CA 91506.`,
          `Packages do not auto-renew. Memberships renew monthly and can be cancelled any time from Access Hub or by contacting info@onefitnessworkout.com, taking effect at the end of the current billing period. Payments are non-refundable except where required by law or approved by ONE Fitness in writing.`,
          `Section 17, Cancellations and no-shows: Cancel or reschedule at least 12 hours before your session at no charge. A booking does not use a session; a session is used only when you check in or your coach marks a no-show. Cancelling within 12 hours is a $15 fee. Cancelling within 4 hours is a $25 fee. Both are charges only — the session goes back to your balance right away. A no-show marked by your coach uses the session and may include the $25 fee.`,
          `Treat coaches, staff, and other clients with respect. We may refuse or end service for unsafe or abusive conduct.`,
          `We do not use photos, videos, or testimonials in marketing without your written permission.`,
        ],
      },
      {
        heading: `Part C: General Terms`,
        paragraphs: [
          `To the fullest extent allowed by law, ONE Fitness liability is limited to the amount you paid us in the 3 months before the claim.`,
          `You agree to indemnify ONE Fitness against claims arising from your misuse of the services or your breach of these terms.`,
          `If a dispute arises, you will first give written notice to info@onefitnessworkout.com and allow 30 days for us to try to resolve it directly. Unresolved disputes are resolved in Los Angeles County, California.`,
          `These terms are governed by California law.`,
          `If one provision is unenforceable, the rest remain in effect.`,
          `We may update these terms. The effective date above shows the latest version.`,
          `Contact: ONE Fitness, 2422 W Victory Blvd, Burbank, CA 91506. Email info@onefitnessworkout.com. Call (818) 223-7001.`,
        ],
      },
      {
        heading: `Part D: Community Standards & Content`,
        paragraphs: [
          `We have zero tolerance for objectionable content or abusive users.`,
          `Reports are reviewed and enforced within 24 hours.`,
          `ONE Fitness | Coaching App provides Report and Block tools.`,
          `Accounts are for people 18 and older. You can permanently delete your account in Profile Settings → Delete Account.`,
        ],
      },
    ],
  },
};
function PolicyPage({ id: e }) {
  let t = POLICIES[e];
  return (
    <article className={`policy-page`} id={e}>
      <a className={`policy-back`} href={`#hero`}>
        Back to ONE Fitness | Coaching App
      </a>
      <div className={`sec-eyebrow`}>{t.effective}</div>
      <h1>{t.title}</h1>
      {t.intro.map((e) => (
        <p key={e}>{e}</p>
      ))}
      {t.sections.map((e) => (
        <section key={e.heading}>
          <h2>{e.heading}</h2>
          {e.paragraphs.map((e) => (
            <p key={e}>{e}</p>
          ))}
        </section>
      ))}
    </article>
  );
}
var PORTAL_TABS = [
    {
      id: `dashboard`,
      label: `Dashboard`,
      icon: LayoutDashboard,
    },
    {
      id: `book`,
      label: `Book`,
      icon: CalendarDays,
    },
    {
      id: `chat`,
      label: `Chat`,
      icon: MessageCircle,
    },
    {
      id: `purchase`,
      label: `Purchase`,
      icon: CreditCard,
    },
    {
      id: `share`,
      label: `Share`,
      icon: Share2,
    },
    {
      id: `workouts`,
      label: `Workouts`,
      icon: Dumbbell,
    },
    {
      id: `nutrition`,
      label: `Nutrition`,
      icon: Apple,
    },
    {
      id: `challenges`,
      label: `Challenges`,
      icon: Trophy,
    },
  ],
  DEMO_SESSIONS = [
    {
      id: `tue-chris`,
      day: `Tue`,
      time: `6:00 PM`,
      coach: `Coach Chris`,
      studio: `EnrichFit Gym`,
      kind: `Semi-Private Coaching`,
      open: 2,
      cap: 4,
    },
    {
      id: `wed-nico`,
      day: `Wed`,
      time: `7:00 AM`,
      coach: `Coach Nico`,
      studio: `EnrichFit Gym`,
      kind: `Semi-Private Coaching`,
      open: 2,
      cap: 4,
    },
    {
      id: `thu-will`,
      day: `Thu`,
      time: `6:00 PM`,
      coach: `Coach Will`,
      studio: `EnrichFit Gym`,
      kind: `Boxing`,
      open: 4,
      cap: 4,
    },
    {
      id: `sat-jesse`,
      day: `Sat`,
      time: `8:00 AM`,
      coach: `Coach Jesse`,
      studio: `Outdoor · Burbank`,
      kind: `Outdoor HIIT`,
      open: 3,
      cap: 4,
    },
    {
      id: `sun-minilik`,
      day: `Sun`,
      time: `10:00 AM`,
      coach: `Coach Minilik`,
      studio: `EnrichFit Gym`,
      kind: `One-on-One Personal Training`,
      open: 1,
      cap: 1,
    },
  ],
  DEMO_CHAT = [
    {
      id: `c1`,
      from: `Coach Chris · 2m ago`,
      text: `Great depth on your squats today—updated your Thursday progression in Plans. Ready for week 4?`,
    },
    {
      id: `c2`,
      from: `Alex M. (Demo)`,
      text: `Locked in! Just booked Thursday 6 PM and shared my workout card.`,
      mine: !0,
    },
  ],
  DEMO_THREADS = [
    {
      id: `alex`,
      name: `Alex M. (Demo)`,
      preview: `Locked in for Thursday 6 PM.`,
    },
    {
      id: `jordan`,
      name: `Jordan K. (Demo)`,
      preview: `Can I move Saturday outdoor?`,
    },
    {
      id: `sam`,
      name: `Sam R. (Demo)`,
      preview: `Macros look good for rest day.`,
    },
  ];
function PortalDemo() {
  let [e, t] = useState(`client`),
    [n, r] = useState(`dashboard`),
    [i, a] = useState(DEMO_SESSIONS),
    [o, s] = useState([`tue-chris`]),
    [c, u] = useState(8),
    [d, f] = useState(DEMO_CHAT),
    [p, m] = useState(``),
    [h, g] = useState(`alex`),
    [_, y] = useState(2),
    [b, ee] = useState(2140),
    [te, ne] = useState(!1),
    [x, S] = useState(
      `Share workouts, coach profiles & program links anywhere.`,
    ),
    [re, ie] = useState(``),
    ae = useMemo(() => {
      let e = i.find((e) => o.includes(e.id));
      return e ? `${e.day} · ${e.time}` : `None yet`;
    }, [o, i]),
    oe = useMemo(() => {
      let e = i.find((e) => o.includes(e.id));
      return e ? `${e.kind} · ${e.coach}` : `Book any coach or studio`;
    }, [o, i]);
  function se(e) {
    (ie(e), window.setTimeout(() => ie(``), 2200));
  }
  function ce(t) {
    t.preventDefault();
    let n = p.trim();
    if (!n) return;
    let r = e === `client` ? `Alex M. (Demo)` : `Coach Chris`;
    (f((e) => [
      ...e,
      {
        id: `${Date.now()}`,
        from: r,
        text: n,
        mine: !0,
      },
    ]),
      m(``),
      window.setTimeout(() => {
        f((t) => [
          ...t,
          {
            id: `${Date.now()}-reply`,
            from: e === `client` ? `Coach Chris · just now` : `Alex M. (Demo)`,
            text:
              e === `client`
                ? `Got it. Same thread stays live on iOS and the web portal.`
                : `Thanks Coach Chris — demo reply from Alex M.`,
          },
        ]);
      }, 500));
  }
  async function le(e, t) {
    try {
      (await navigator.clipboard.writeText(t),
        S(`${e} copied. Demo link only.`),
        se(`${e} copied.`));
    } catch {
      S(`${e}: ${t}`);
    }
  }
  return (
    <section className={`portal-wrap`} id={`portal`}>
      <div className={`portal-frame`}>
        <div className={`portal-topbar`}>
          <div className={`portal-chrome`}>
            <span />
            <span />
            <span />
            <span className={`portal-url`}>portal.onefitnessworkout.com</span>
          </div>
          <div
            className={`role-toggle`}
            role={`tablist`}
            aria-label={`Portal role`}
          >
            <button
              type={`button`}
              className={`role-pill ${e === `coach` ? `active` : ``}`}
              onClick={() => {
                (t(`coach`), r(`dashboard`));
              }}
            >
              Coach View
            </button>
            <button
              type={`button`}
              className={`role-pill ${e === `client` ? `active` : ``}`}
              onClick={() => {
                (t(`client`), r(`dashboard`));
              }}
            >
              Client View
            </button>
          </div>
          <span className={`parity`}>
            <span className={`dot dot-green`} />
            Live Web Portal · Synced with iOS
          </span>
        </div>
        <div className={`portal-body`}>
          <aside className={`portal-rail`} aria-label={`Portal sections`}>
            {PORTAL_TABS.map((e) => {
              let Icon = e.icon;
              return (
                <button
                  key={e.id}
                  type={`button`}
                  className={`rail-item ${n === e.id ? `active` : ``}`}
                  onClick={() => r(e.id)}
                >
                  <Icon size={16} />
                  {e.label}
                  {e.id === `book` ? (
                    <span className={`rail-tag`}>Open</span>
                  ) : null}
                </button>
              );
            })}
          </aside>
          <p className={`rail-hint`}>
            Swipe the tabs to reach Nutrition and Challenges.
          </p>
          <div className={`portal-main`}>
            <div className={`demo-banner`}>
              Interactive demo · Fake names only · Live booking and purchase
              happen in the real portal
            </div>
            {e === `client` ? (
              <ClientPortalDemo
                tab={n}
                sessionsLeft={c}
                nextBooked={ae}
                nextCoach={oe}
                slots={i}
                bookedIds={o}
                messages={d}
                draft={p}
                loggedSets={_}
                kcal={b}
                challengeLogged={te}
                shareNote={x}
                onDraft={m}
                onSend={ce}
                onBook={function (e) {
                  let t = i.find((t) => t.id === e);
                  t &&
                    (o.includes(e)
                      ? se(`Already booked in this demo.`)
                      : t.open <= 0
                        ? se(
                            `That session is full. Join the waitlist in the live portal.`,
                          )
                        : c <= 0
                          ? se(
                              `No demo sessions left. Purchase in the live portal.`,
                            )
                          : (a((t) =>
                              t.map((t) =>
                                t.id === e
                                  ? {
                                      ...t,
                                      open: t.open - 1,
                                    }
                                  : t,
                              ),
                            ),
                            s((t) => [...t, e]),
                            u((e) => e - 1),
                            se(`Booked ${t.kind} with ${t.coach}.`)));
                }}
                onLogSet={() => y((e) => Math.min(4, e + 1))}
                onLogMeal={() => ee((e) => e + 180)}
                onChallenge={() => ne(!0)}
                onShare={le}
                onOpenTab={r}
              />
            ) : (
              <CoachPortalDemo
                tab={n}
                slots={i}
                messages={d}
                draft={p}
                coachThread={h}
                challengeLogged={te}
                shareNote={x}
                onDraft={m}
                onSend={ce}
                onThread={g}
                onShare={le}
                onOpenTab={r}
              />
            )}
          </div>
          <aside className={`portal-right`}>
            <div className={`right-label`}>
              <span>{e === `client` ? `Direct Coach Chat` : `Floor Chat`}</span>
              <span className={`live-sync`}>Live Sync</span>
            </div>
            {d.slice(-3).map((e) => (
              <div key={e.id} className={`chat-bubble ${e.mine ? `mine` : ``}`}>
                <strong>{e.from}</strong>
                {e.text}
              </div>
            ))}
            <div className={`share-strip`}>
              <div className={`share-kicker`}>One-Tap Share</div>
              <div className={`share-copy`}>{x}</div>
            </div>
            <a
              className={`btn btn-neon btn-block`}
              href={PORTAL_LOGIN_URL}
              target={`_blank`}
              rel={`noreferrer`}
            >
              Open Live Portal
              <ArrowRight size={15} />
            </a>
          </aside>
        </div>
      </div>
      {re ? (
        <div className={`toast`} role={`status`}>
          {re}
        </div>
      ) : null}
    </section>
  );
}
function ClientPortalDemo({
  tab: e,
  sessionsLeft: t,
  nextBooked: n,
  nextCoach: r,
  slots: i,
  bookedIds: a,
  messages: o,
  draft: s,
  loggedSets: c,
  kcal: l,
  challengeLogged: u,
  shareNote: d,
  onDraft: f,
  onSend: p,
  onBook: m,
  onLogSet: h,
  onLogMeal: g,
  onChallenge: _,
  onShare: v,
  onOpenTab: y,
}) {
  if (e === `dashboard`) {
    let e = i.find((e) => e.id === `tue-chris`) ?? i[0];
    return (
      <>
        <div className={`portal-greeting`}>
          <div>
            <h3>Hey Alex, it's lifting day.</h3>
            <span>Demo Preview · Same login across iOS & Web</span>
          </div>
          <span className={`pill pill-green`}>1 Active Challenge · Week 3</span>
        </div>
        <div className={`kpi-row`}>
          <div className={`kpi`}>
            <div className={`kpi-label`}>Sessions Remaining</div>
            <div className={`kpi-val`}>
              {t} <span>/ 12 mo</span>
            </div>
            <div className={`kpi-sub green`}>Use with any coach or studio</div>
          </div>
          <div className={`kpi`}>
            <div className={`kpi-label`}>Next Booked Session</div>
            <div className={`kpi-val compact`}>{n}</div>
            <div className={`kpi-sub`}>{r}</div>
          </div>
          <div className={`kpi`}>
            <div className={`kpi-label`}>Today's Nutrition</div>
            <div className={`kpi-val`}>
              {l.toLocaleString()} <span>kcal</span>
            </div>
            <div className={`kpi-sub blue`}>Training Day Macros On Track</div>
          </div>
        </div>
        <div className={`session-card`}>
          <div>
            <div className={`session-kicker`}>
              Quick Book ·{" "}
              {e.studio.includes(`Burbank`)
                ? e.studio
                : `${e.studio} · Burbank`}
            </div>
            <div className={`session-title`}>
              {e.kind} · {e.open} open {e.open === 1 ? `spot` : `spots`}
            </div>
            <div className={`session-copy`}>
              Personalized program logged in lb/kg · Real-time timer & PR
              tracking
            </div>
          </div>
          <button
            className={`btn btn-neon btn-sm`}
            type={`button`}
            onClick={() => m(e.id)}
          >
            {a.includes(e.id) ? `Booked` : `Book Spot`}
          </button>
        </div>
        <div className={`quick-row`}>
          <button
            type={`button`}
            className={`btn btn-ghost btn-sm`}
            onClick={() => y(`chat`)}
          >
            Open Chat
          </button>
          <button
            type={`button`}
            className={`btn btn-ghost btn-sm`}
            onClick={() => y(`purchase`)}
          >
            View Plans
          </button>
          <button
            type={`button`}
            className={`btn btn-ghost btn-sm`}
            onClick={() => y(`challenges`)}
          >
            Active Challenge
          </button>
        </div>
      </>
    );
  }
  return e === `book` ? (
    <>
      <PortalGreeting
        title={`Book any coach or studio`}
        copy={`Clients are never assigned to one coach. Use a session with whoever is on the floor.`}
      />
      <div className={`stack`}>
        {i.map((e) => (
          <div key={e.id} className={`session-card`}>
            <div>
              <div className={`session-kicker`}>
                {e.day} · {e.time} · {e.studio}
              </div>
              <div className={`session-title`}>
                {e.kind} · {e.coach}
              </div>
              <div className={`session-copy`}>
                {e.open} open {e.open === 1 ? `spot` : `spots`}
              </div>
            </div>
            <button
              className={`btn btn-neon btn-sm`}
              type={`button`}
              onClick={() => m(e.id)}
              disabled={a.includes(e.id)}
            >
              {a.includes(e.id) ? `Booked` : `Book`}
            </button>
          </div>
        ))}
      </div>
    </>
  ) : e === `chat` ? (
    <>
      <PortalGreeting
        title={`Real-time chat`}
        copy={`Demo thread with Coach Chris. Replies stay in this preview.`}
      />
      <ChatPane messages={o} draft={s} onDraft={f} onSend={p} />
    </>
  ) : e === `purchase` ? (
    <>
      <PortalGreeting
        title={`Purchase & plans`}
        copy={`Demo wallet only. Real checkout opens the live portal.`}
      />
      <div className={`stack`}>
        {[
          [`Semi-Private Coaching · 12 Sessions/mo`, `$348/mo`],
          [`Semi-Private Coaching · 20 Sessions`, `$800`],
          [`One-on-One Personal Training · 8 Sessions`, `$760`],
          [`Personalized Workout Program`, `$70/mo`],
        ].map(([e, t]) => (
          <div key={e} className={`session-card`}>
            <div>
              <div className={`session-title`}>{e}</div>
              <div className={`session-copy`}>
                Purchase in the live portal or iOS app
              </div>
            </div>
            <div className={`price-inline`}>
              <strong>{t}</strong>
              <a
                className={`btn btn-neon btn-sm`}
                href={planBuyUrl(
                  e.includes(`12 Sessions`)
                    ? `semi-private-monthly-12`
                    : e.includes(`20 Sessions`)
                      ? `semi-private-package-20`
                      : e.includes(`One-on-One`)
                        ? `one-on-one-8`
                        : `personalized-workout-program`,
                )}
                target={`_blank`}
                rel={`noreferrer`}
              >
                Buy
              </a>
            </div>
          </div>
        ))}
      </div>
    </>
  ) : e === `share` ? (
    <>
      <PortalGreeting title={`Share & invite`} copy={d} />
      <div className={`stack`}>
        <ShareCard
          title={`Workout card`}
          copy={`Alex M. (Demo) · Squat day · 185 lb`}
          onClick={() =>
            v(
              `Workout card`,
              `https://portal.onefitnessworkout.com/share/demo-workout`,
            )
          }
        />
        <ShareCard
          title={`Coach profile`}
          copy={`Coach Chris · Public profile`}
          onClick={() =>
            v(
              `Coach profile`,
              `https://portal.onefitnessworkout.com/share/coach-chris`,
            )
          }
        />
        <ShareCard
          title={`Program link`}
          copy={`Week 4 strength progression`}
          onClick={() =>
            v(
              `Program link`,
              `https://portal.onefitnessworkout.com/share/demo-program`,
            )
          }
        />
      </div>
    </>
  ) : e === `workouts` ? (
    <>
      <PortalGreeting
        title={`Live workout`}
        copy={`Log sets in lb. Demo progress stays in this preview.`}
      />
      <div className={`session-card`}>
        <div>
          <div className={`session-kicker`}>Today · Lower Strength</div>
          <div className={`session-title`}>Back Squat · 4 × 6</div>
          <div className={`session-copy`}>
            {c} of 4 demo sets logged · Timer ready
          </div>
        </div>
        <button className={`btn btn-neon btn-sm`} type={`button`} onClick={h}>
          Log Set
        </button>
      </div>
      <div className={`meter`}>
        <span
          style={{
            width: `${(c / 4) * 100}%`,
          }}
        />
      </div>
    </>
  ) : e === `nutrition` ? (
    <>
      <PortalGreeting
        title={`Nutrition & macros`}
        copy={`Training-day targets for the demo client.`}
      />
      <div className={`kpi-row`}>
        <div className={`kpi`}>
          <div className={`kpi-label`}>Calories</div>
          <div className={`kpi-val compact`}>{l.toLocaleString()}</div>
          <div className={`kpi-sub blue`}>Target 2,400</div>
        </div>
        <div className={`kpi`}>
          <div className={`kpi-label`}>Protein</div>
          <div className={`kpi-val compact`}>168g</div>
          <div className={`kpi-sub green`}>On track</div>
        </div>
        <div className={`kpi`}>
          <div className={`kpi-label`}>Carbs</div>
          <div className={`kpi-val compact`}>210g</div>
          <div className={`kpi-sub`}>Training day</div>
        </div>
      </div>
      <button className={`btn btn-neon btn-sm`} type={`button`} onClick={g}>
        Log Demo Meal · +180 kcal
      </button>
    </>
  ) : (
    <>
      <PortalGreeting
        title={`Active challenge`}
        copy={`Clients participate in one active challenge at a time.`}
      />
      <div className={`session-card`}>
        <div>
          <div className={`session-kicker`}>Week 3 · Gym-wide</div>
          <div className={`session-title`}>Lift Streak Challenge</div>
          <div className={`session-copy`}>
            {u
              ? `Today checked in. One challenge stays active.`
              : `Check in to keep the streak.`}
          </div>
        </div>
        <button className={`btn btn-neon btn-sm`} type={`button`} onClick={_}>
          {u ? `Checked In` : `Check In`}
        </button>
      </div>
      <p className={`fine-print`}>
        A second challenge stays locked until this one ends.
      </p>
    </>
  );
}
function CoachPortalDemo({
  tab: e,
  slots: t,
  messages: n,
  draft: r,
  coachThread: i,
  challengeLogged: a,
  shareNote: o,
  onDraft: s,
  onSend: c,
  onThread: l,
  onShare: u,
  onOpenTab: d,
}) {
  return e === `dashboard` ? (
    <>
      <div className={`portal-greeting`}>
        <div>
          <h3>Coach Chris · today's floor.</h3>
          <span>Demo Preview · Schedules, chats, and programs</span>
        </div>
        <span className={`pill pill-green`}>Semi-Private Cap: 4</span>
      </div>
      <div className={`kpi-row`}>
        <div className={`kpi`}>
          <div className={`kpi-label`}>Sessions Today</div>
          <div className={`kpi-val`}>5</div>
          <div className={`kpi-sub green`}>Any client can book you</div>
        </div>
        <div className={`kpi`}>
          <div className={`kpi-label`}>Open Spots</div>
          <div className={`kpi-val`}>{t.reduce((e, t) => e + t.open, 0)}</div>
          <div className={`kpi-sub`}>Across demo sessions</div>
        </div>
        <div className={`kpi`}>
          <div className={`kpi-label`}>Unread Chats</div>
          <div className={`kpi-val`}>3</div>
          <div className={`kpi-sub blue`}>Demo clients only</div>
        </div>
      </div>
      <div className={`session-card`}>
        <div>
          <div className={`session-kicker`}>
            Next on the floor · EnrichFit Gym
          </div>
          <div className={`session-title`}>Semi-Private Coaching · 6:00 PM</div>
          <div className={`session-copy`}>
            Alex M. (Demo) is booked.{" "}
            {t.find((e) => e.id === `tue-chris`)?.open ?? 2} open spots.
          </div>
        </div>
        <button
          className={`btn btn-neon btn-sm`}
          type={`button`}
          onClick={() => d(`book`)}
        >
          Manage
        </button>
      </div>
    </>
  ) : e === `book` ? (
    <>
      <PortalGreeting
        title={`Coach schedule`}
        copy={`See who booked. Clients choose any open coach.`}
      />
      <div className={`stack`}>
        {t.map((e) => (
          <div key={e.id} className={`session-card`}>
            <div>
              <div className={`session-kicker`}>
                {e.day} · {e.time}
              </div>
              <div className={`session-title`}>
                {e.kind} · {e.coach}
              </div>
              <div className={`session-copy`}>
                {e.cap - e.open} booked · {e.open} open · cap {e.cap}
              </div>
            </div>
          </div>
        ))}
      </div>
    </>
  ) : e === `chat` ? (
    <>
      <PortalGreeting
        title={`Client chats`}
        copy={`Demo inbox. No real client data.`}
      />
      <div className={`thread-row`}>
        {DEMO_THREADS.map((e) => (
          <button
            key={e.id}
            type={`button`}
            className={`thread-pill ${i === e.id ? `active` : ``}`}
            onClick={() => l(e.id)}
          >
            {e.name}
          </button>
        ))}
      </div>
      <ChatPane messages={n} draft={r} onDraft={s} onSend={c} />
    </>
  ) : e === `purchase` ? (
    <>
      <PortalGreeting
        title={`Payroll snapshot`}
        copy={`Demo numbers for the coach view. Live payroll stays in the portal.`}
      />
      <div className={`kpi-row`}>
        <div className={`kpi`}>
          <div className={`kpi-label`}>Sessions This Week</div>
          <div className={`kpi-val`}>18</div>
        </div>
        <div className={`kpi`}>
          <div className={`kpi-label`}>Demo Payout</div>
          <div className={`kpi-val compact`}>$1,240</div>
        </div>
        <div className={`kpi`}>
          <div className={`kpi-label`}>Pending</div>
          <div className={`kpi-val compact`}>$310</div>
        </div>
      </div>
      <a
        className={`btn btn-neon btn-sm`}
        href={PORTAL_LOGIN_URL}
        target={`_blank`}
        rel={`noreferrer`}
      >
        Open Live Payroll
      </a>
    </>
  ) : e === `share` ? (
    <>
      <PortalGreeting title={`Share from the coach side`} copy={o} />
      <div className={`stack`}>
        <ShareCard
          title={`Open session`}
          copy={`Thursday 6 PM · Semi-Private Coaching`}
          onClick={() =>
            u(
              `Session link`,
              `https://portal.onefitnessworkout.com/share/demo-session`,
            )
          }
        />
        <ShareCard
          title={`Program`}
          copy={`Week 4 progression for the demo squad`}
          onClick={() =>
            u(
              `Program`,
              `https://portal.onefitnessworkout.com/share/demo-program`,
            )
          }
        />
      </div>
    </>
  ) : e === `workouts` ? (
    <>
      <PortalGreeting
        title={`Programs`}
        copy={`Update cues and progressions for demo clients.`}
      />
      <div className={`session-card`}>
        <div>
          <div className={`session-kicker`}>Alex M. (Demo)</div>
          <div className={`session-title`}>Week 4 · Lower Strength</div>
          <div className={`session-copy`}>
            Squat progression updated after today's depth check.
          </div>
        </div>
      </div>
    </>
  ) : e === `nutrition` ? (
    <>
      <PortalGreeting
        title={`Client macros`}
        copy={`At-a-glance demo view. No real client records.`}
      />
      <div className={`stack`}>
        {[
          `Alex M. (Demo) · 2,140 kcal · on track`,
          `Jordan K. (Demo) · 1,980 kcal · protein short`,
          `Sam R. (Demo) · rest-day macros set`,
        ].map((e) => (
          <div key={e} className={`session-card`}>
            <div className={`session-title`}>{e}</div>
          </div>
        ))}
      </div>
    </>
  ) : (
    <>
      <PortalGreeting
        title={`Challenge board`}
        copy={`One active challenge at a time for every client.`}
      />
      <div className={`session-card`}>
        <div>
          <div className={`session-kicker`}>Current gym challenge</div>
          <div className={`session-title`}>Lift Streak · Week 3</div>
          <div className={`session-copy`}>
            {a
              ? `Alex M. (Demo) checked in today.`
              : `Waiting on demo check-ins. Clients cannot stack a second challenge.`}
          </div>
        </div>
      </div>
    </>
  );
}
function PortalGreeting({ title: e, copy: t }) {
  return (
    <div className={`portal-greeting`}>
      <div>
        <h3>{e}</h3>
        <span>{t}</span>
      </div>
    </div>
  );
}
function ChatPane({ messages: e, draft: t, onDraft: n, onSend: r }) {
  return (
    <div className={`chat-pane`}>
      <div className={`chat-log`}>
        {e.map((e) => (
          <div key={e.id} className={`chat-bubble ${e.mine ? `mine` : ``}`}>
            <strong>{e.from}</strong>
            {e.text}
          </div>
        ))}
      </div>
      <form className={`chat-form`} onSubmit={r}>
        <input
          value={t}
          onChange={(e) => n(e.target.value)}
          placeholder={`Write a demo message`}
          aria-label={`Demo chat message`}
        />
        <button className={`btn btn-neon btn-sm`} type={`submit`}>
          Send
        </button>
      </form>
    </div>
  );
}
function ShareCard({ title: e, copy: t, onClick: n }) {
  return (
    <div className={`session-card`}>
      <div>
        <div className={`session-title`}>{e}</div>
        <div className={`session-copy`}>{t}</div>
      </div>
      <button className={`btn btn-ghost btn-sm`} type={`button`} onClick={n}>
        Copy Link
      </button>
    </div>
  );
}
var PRICING_GROUPS = [
  {
    id: `monthly`,
    title: `Semi-Private Coaching · Monthly`,
    note: `Up to 4 clients/coach · Auto-renews monthly · Cancel anytime`,
    featured: !0,
  },
  {
    id: `packages`,
    title: `Semi-Private Coaching · Packages`,
    note: `One-time packs · No renewal · Use with any coach`,
  },
  {
    id: `one-on-one`,
    title: `One-on-One Personal Training`,
    note: `Private 1:1 coaching · Individualized training & nutrition`,
  },
  {
    id: `programs`,
    title: `Digital Programs`,
    note: `Monthly subscriptions · Built for your goals`,
  },
];
function PricingSection() {
  let [e, t] = useState(`all`),
    n = useMemo(
      () => PRICING_GROUPS.filter((t) => e === `all` || t.id === e),
      [e],
    );
  return (
    <section className={`section`} id={`pricing`}>
      <div className={`sec-head`}>
        <div>
          <div className={`sec-eyebrow`}>
            Live App Pricing · Transparent & Flexible
          </div>
          <h2 className={`sec-title`}>Choose how you train.</h2>
        </div>
        <div className={`pricing-head-actions`}>
          <p className={`sec-sub`}>
            All 15 active plans synced from ONE Fitness | Coaching App. Purchase
            in the app or in the Web Portal.
          </p>
          <BookAssessmentButton />
        </div>
      </div>
      <div
        className={`filter-row`}
        role={`tablist`}
        aria-label={`Pricing categories`}
      >
        {PLAN_FILTERS.map((n) => (
          <button
            key={n.id}
            type={`button`}
            className={`filter-pill ${e === n.id ? `active` : ``}`}
            onClick={() => t(n.id)}
          >
            {n.label}
          </button>
        ))}
      </div>
      <div
        className={`pricing-grid ${e === `all` ? `` : `pricing-grid-filtered`}`}
      >
        {n.map((e) => {
          let t = PLANS.filter((t) => t.category === e.id);
          return (
            <article
              key={e.id}
              className={`price-box ${e.featured ? `featured` : ``}`}
            >
              <h3>{e.title}</h3>
              <div className={`p-note`}>{e.note}</div>
              {t.map((e) => (
                <div key={e.id} className={`price-row`}>
                  <span
                    className={`pr-left ${e.category === `programs` ? `` : `nowrap`}`}
                  >
                    {e.name}
                  </span>
                  {e.perSession ? (
                    <span className={`pr-mid ${e.highlight ? `green` : ``}`}>
                      {e.perSession}
                    </span>
                  ) : (
                    <span className={`pr-mid`} />
                  )}
                  <span className={`pr-right`}>{e.price}</span>
                  <a
                    className={`price-cta`}
                    href={planBuyUrl(e.slug)}
                    target={`_blank`}
                    rel={`noreferrer`}
                  >
                    Buy
                  </a>
                </div>
              ))}
              {e.id === `programs` ? (
                <p className={`price-foot`}>
                  Separate training and rest day macros + custom lift
                  progressions.
                </p>
              ) : null}
            </article>
          );
        })}
      </div>
      <p className={`cancel-summary`}>
        Cancel or reschedule at least 12 hours before your session at no charge.
        A booking does not use a session; a session is used only when you check
        in or your coach marks a no-show. Cancelling within 12 hours is a $15
        fee, and cancelling within 4 hours is a $25 fee. Both are charges only —
        the session goes back to your balance right away.{" "}
        <a href={`#cancellation`}>Read the Cancellation Policy</a>
      </p>
    </section>
  );
}
function readHash() {
  return window.location.hash.replace(/^#/, ``);
}
function App() {
  var e;
  let [t, n] = useState(readHash),
    r =
      (e = t) === `privacy` || e === `terms` || e === `cancellation` ? t : null;
  return (
    useEffect(() => {
      let e = () => n(readHash());
      return (
        window.addEventListener(`hashchange`, e),
        () => window.removeEventListener(`hashchange`, e)
      );
    }, []),
    useEffect(() => {
      r
        ? window.scrollTo(0, 0)
        : t && document.getElementById(t)?.scrollIntoView();
    }, [t, r]),
    (
      <div className={`page`}>
        <a className={`skip-link`} href={r ? `#${r}` : `#hero`}>
          Skip to content
        </a>
        <SiteHeader />
        <main>
          {r ? (
            <PolicyPage id={r} />
          ) : (
            <>
              <HeroSection />
              <PortalDemo />
              <PlatformSection />
              <AboutSection />
              <CoachingStylesSection />
              <PricingSection />
              <CoachesSection />
              <DownloadSection />
            </>
          )}
        </main>
        <SiteFooter />
      </div>
    )
  );
}
export default App;
