using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;

namespace SpellCheck.App;

/// <summary>The small progress ring by the mouse. One turn is the expected response time.</summary>
internal sealed class RingWindow : Window
{
    private const double Diameter = 28, Thickness = 4;
    /// <summary>Dash lengths are measured in multiples of the stroke thickness.</summary>
    private const double Circumference = Math.PI * (Diameter - Thickness) / Thickness;

    private readonly Ellipse progress = Circle(Color.FromRgb(48, 212, 87));

    public RingWindow()
    {
        Title = "SpellCheck working";
        ThemeMode = ThemeMode.None;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ShowInTaskbar = false;
        ShowActivated = false;
        Topmost = true;
        ResizeMode = ResizeMode.NoResize;
        Width = Height = 40;
        progress.StrokeDashArray = [Circumference, Circumference];
        progress.RenderTransform = new RotateTransform(-90, Diameter / 2, Diameter / 2);
        Content = new System.Windows.Controls.Grid
        {
            Children = { new Ellipse { Fill = new SolidColorBrush(Color.FromArgb(190, 28, 28, 30)), Width = 38, Height = 38 }, Circle(Color.FromArgb(70, 255, 255, 255)), progress },
        };
        SourceInitialized += (_, _) => Native.MakeClickThrough(new WindowInteropHelper(this).Handle);
    }

    private static Ellipse Circle(Color color) => new() { Width = Diameter, Height = Diameter, StrokeThickness = Thickness, Stroke = new SolidColorBrush(color) };

    public void Start(double? expectedSeconds)
    {
        var (mouse, work, scale) = Native.CurrentScreen();
        var size = (int)(40 * scale);
        var x = Math.Clamp(mouse.X - size / 2, work.Left, Math.Max(work.Left, work.Right - size));
        var y = mouse.Y - size - (int)(12 * scale);
        if (y < work.Top) y = mouse.Y + (int)(28 * scale);
        Native.Move(new WindowInteropHelper(this).EnsureHandle(), x, y);
        progress.BeginAnimation(Shape.StrokeDashOffsetProperty,
            new DoubleAnimation(Circumference, 0, TimeSpan.FromSeconds(Math.Max(expectedSeconds ?? 1, 0.2))) { RepeatBehavior = RepeatBehavior.Forever });
        Show();
    }

    public void Stop()
    {
        progress.BeginAnimation(Shape.StrokeDashOffsetProperty, null);
        Hide();
    }
}
