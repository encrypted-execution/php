<?php
/**
 * Simple PHP Demo App
 * Demonstrates PHP functionality with Encrypted Execution
 */

session_start();

// Initialize visit counter
if (!isset($_SESSION['visits'])) {
    $_SESSION['visits'] = 0;
}
$_SESSION['visits']++;

// Handle form submission
$message = '';
if ($_SERVER['REQUEST_METHOD'] === 'POST' && isset($_POST['name'])) {
    $name = htmlspecialchars($_POST['name']);
    $message = "Hello, {$name}! Welcome to Encrypted Execution PHP.";
}

// Get PHP version and configuration
$phpVersion = phpversion();
$extensions = get_loaded_extensions();
sort($extensions);

?>
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Encrypted Execution PHP Demo</title>
    <style>
        * {
            margin: 0;
            padding: 0;
            box-sizing: border-box;
        }

        body {
            font-family: 'Segoe UI', Tahoma, Geneva, Verdana, sans-serif;
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            min-height: 100vh;
            padding: 20px;
        }

        .container {
            max-width: 900px;
            margin: 0 auto;
            background: white;
            border-radius: 10px;
            box-shadow: 0 10px 40px rgba(0,0,0,0.2);
            overflow: hidden;
        }

        header {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            padding: 30px;
            text-align: center;
        }

        header h1 {
            font-size: 2.5em;
            margin-bottom: 10px;
        }

        header p {
            font-size: 1.1em;
            opacity: 0.9;
        }

        .content {
            padding: 30px;
        }

        .card {
            background: #f8f9fa;
            border-radius: 8px;
            padding: 20px;
            margin-bottom: 20px;
            border-left: 4px solid #667eea;
        }

        .card h2 {
            color: #333;
            margin-bottom: 15px;
            font-size: 1.5em;
        }

        .success-message {
            background: #d4edda;
            border-left-color: #28a745;
            color: #155724;
            padding: 15px;
            border-radius: 5px;
            margin-bottom: 20px;
        }

        form {
            margin-top: 15px;
        }

        .form-group {
            margin-bottom: 15px;
        }

        label {
            display: block;
            margin-bottom: 5px;
            color: #555;
            font-weight: 500;
        }

        input[type="text"] {
            width: 100%;
            padding: 10px;
            border: 2px solid #ddd;
            border-radius: 5px;
            font-size: 1em;
            transition: border-color 0.3s;
        }

        input[type="text"]:focus {
            outline: none;
            border-color: #667eea;
        }

        button {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            padding: 12px 30px;
            border: none;
            border-radius: 5px;
            font-size: 1em;
            cursor: pointer;
            transition: transform 0.2s;
        }

        button:hover {
            transform: translateY(-2px);
        }

        .info-grid {
            display: grid;
            grid-template-columns: repeat(auto-fit, minmax(200px, 1fr));
            gap: 15px;
            margin-top: 15px;
        }

        .info-item {
            background: white;
            padding: 15px;
            border-radius: 5px;
            text-align: center;
        }

        .info-item strong {
            display: block;
            color: #667eea;
            font-size: 1.8em;
            margin-bottom: 5px;
        }

        .info-item span {
            color: #666;
            font-size: 0.9em;
        }

        .extensions {
            display: flex;
            flex-wrap: wrap;
            gap: 8px;
            margin-top: 15px;
        }

        .extension-tag {
            background: #667eea;
            color: white;
            padding: 5px 12px;
            border-radius: 15px;
            font-size: 0.85em;
        }

        footer {
            background: #f8f9fa;
            padding: 20px;
            text-align: center;
            color: #666;
            border-top: 1px solid #dee2e6;
        }

        .checkmark {
            color: #28a745;
            font-size: 1.2em;
        }
    </style>
</head>
<body>
    <div class="container">
        <header>
            <h1>🔐 Encrypted Execution PHP</h1>
            <p>PHP with Parser-Level Protection</p>
        </header>

        <div class="content">
            <?php if ($message): ?>
                <div class="success-message">
                    <strong>✓ Success!</strong> <?php echo $message; ?>
                </div>
            <?php endif; ?>

            <div class="card">
                <h2>Interactive Demo</h2>
                <p>Test PHP form handling and sessions:</p>
                <form method="POST" action="">
                    <div class="form-group">
                        <label for="name">Enter your name:</label>
                        <input type="text" id="name" name="name" placeholder="Your name" required>
                    </div>
                    <button type="submit">Submit</button>
                </form>
            </div>

            <div class="card">
                <h2>Session Information</h2>
                <div class="info-grid">
                    <div class="info-item">
                        <strong><?php echo $_SESSION['visits']; ?></strong>
                        <span>Page Visits</span>
                    </div>
                    <div class="info-item">
                        <strong><?php echo session_id() ? '✓' : '✗'; ?></strong>
                        <span>Session Active</span>
                    </div>
                    <div class="info-item">
                        <strong><?php echo date('H:i:s'); ?></strong>
                        <span>Current Time</span>
                    </div>
                </div>
            </div>

            <div class="card">
                <h2>PHP Configuration</h2>
                <div class="info-grid">
                    <div class="info-item">
                        <strong><?php echo $phpVersion; ?></strong>
                        <span>PHP Version</span>
                    </div>
                    <div class="info-item">
                        <strong><?php echo count($extensions); ?></strong>
                        <span>Extensions Loaded</span>
                    </div>
                    <div class="info-item">
                        <strong><?php echo php_sapi_name(); ?></strong>
                        <span>SAPI</span>
                    </div>
                </div>
            </div>

            <div class="card">
                <h2>Loaded Extensions</h2>
                <div class="extensions">
                    <?php foreach (array_slice($extensions, 0, 30) as $ext): ?>
                        <span class="extension-tag"><?php echo $ext; ?></span>
                    <?php endforeach; ?>
                    <?php if (count($extensions) > 30): ?>
                        <span class="extension-tag">+<?php echo count($extensions) - 30; ?> more</span>
                    <?php endif; ?>
                </div>
            </div>

            <div class="card">
                <h2>System Status</h2>
                <p><span class="checkmark">✓</span> PHP is running correctly</p>
                <p><span class="checkmark">✓</span> Sessions are working</p>
                <p><span class="checkmark">✓</span> Form processing is functional</p>
                <p><span class="checkmark">✓</span> All <?php echo count($extensions); ?> extensions loaded successfully</p>
            </div>
        </div>

        <footer>
            <p><strong>Encrypted Execution PHP Demo</strong></p>
            <p>This application runs on PHP with scrambled keywords for enhanced security.</p>
            <p style="margin-top: 10px; font-size: 0.9em;">
                <a href="https://encrypted-execution.com" style="color: #667eea; text-decoration: none;">Learn more about Encrypted Execution</a>
            </p>
        </footer>
    </div>
</body>
</html>
