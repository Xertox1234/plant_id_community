"""
Server-rendered blog post pages (Sentry HOUSEPLANT-MD-BACKEND-9).

`blog/blog_post_page.html` used `{% image %}` without loading
`wagtailimages_tags`. Django compiles the whole template before it renders,
so every Wagtail-served blog post page raised TemplateSyntaxError (a 500),
with or without a featured image. No test rendered the page through Wagtail's
serve view, so it went unnoticed until a live visit on 2026-12-18.

These tests hit the real URLconf through the Django test client, and compile
every blog template so a missing `{% load %}` anywhere fails here first.
"""

from datetime import date
from pathlib import Path

from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.template.loader import get_template
from django.test import TestCase
from wagtail.images import get_image_model
from wagtail.images.tests.utils import get_test_image_file
from wagtail.models import Site

from ..models import BlogIndexPage, BlogPostPage

User = get_user_model()


class BlogPostPageRenderTestCase(TestCase):
    def setUp(self):
        cache.clear()
        self.user = User.objects.create_user(
            username="renderauthor", email="render@example.com"
        )
        root = Site.objects.get(is_default_site=True).root_page
        self.blog_index = BlogIndexPage(title="Render Blog", slug="render-blog")
        root.add_child(instance=self.blog_index)

    def tearDown(self):
        cache.clear()

    def _add_post(self, slug: str, **extra) -> BlogPostPage:
        post = BlogPostPage(
            title="Killed by kindness",
            slug=slug,
            author=self.user,
            publish_date=date.today(),
            introduction="<p>intro</p>",
            content_blocks=[],
            **extra,
        )
        self.blog_index.add_child(instance=post)
        return post

    def test_post_with_featured_image_renders(self):
        image = get_image_model().objects.create(
            title="Hero", file=get_test_image_file(filename="hero.png")
        )
        post = self._add_post("with-image", featured_image=image)

        response = self.client.get(post.url)

        self.assertEqual(response.status_code, 200)
        self.assertTemplateUsed(response, "blog/blog_post_page.html")
        self.assertContains(response, "Killed by kindness")
        self.assertContains(response, ".fill-800x400")

    def test_post_without_featured_image_renders(self):
        post = self._add_post("no-image")

        response = self.client.get(post.url)

        self.assertEqual(response.status_code, 200)
        self.assertContains(response, "Killed by kindness")
        self.assertNotContains(response, 'class="featured-image"')


class BlogTemplatesCompileTestCase(TestCase):
    def test_every_blog_template_compiles(self):
        # get_template() parses the template, so a tag used without its
        # {% load %} raises TemplateSyntaxError here, not on a live request.
        template_dir = Path(settings.BASE_DIR) / "templates"
        names = sorted(
            path.relative_to(template_dir).as_posix()
            for path in (template_dir / "blog").rglob("*.html")
        )
        self.assertIn("blog/blog_post_page.html", names)
        for name in names:
            with self.subTest(template=name):
                get_template(name)
