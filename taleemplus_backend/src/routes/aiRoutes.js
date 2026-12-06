const express = require('express');
const controller = require('../controllers/aiController');
const { authenticateToken } = require('../middleware/authMiddleware');
const { authorizeRoles } = require('../middleware/roleMiddleware');
const { createRateLimiter } = require('../middleware/rateLimit');

const router = express.Router();
// Each call can reach a metered external API: cap per signed-in user.
const aiLimiter = createRateLimiter({ max: 30, keyGenerator: (req) => `ai:${req.user?.id || req.ip}` });
// OCR is one call per page, so a multi-page scan needs a larger allowance.
const ocrLimiter = createRateLimiter({ max: 80, keyGenerator: (req) => `ai-ocr:${req.user?.id || req.ip}` });

router.use(authenticateToken);
router.get('/status', controller.status);
router.post('/ocr', ocrLimiter, controller.ocr);
router.post('/summarize', aiLimiter, controller.summarize);
router.post('/grade', authorizeRoles('ADMIN', 'TEACHER'), aiLimiter, controller.grade);

module.exports = router;
